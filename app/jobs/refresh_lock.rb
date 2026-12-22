require 'redis-client'

# Per-(kind, symbol) lock so a symbol never has two refresh jobs of the same
# kind queued or running at once. SET NX EX: the TTL frees the lock if a worker
# dies mid-job.
#
# The coordinator takes the lock when it enqueues; the job releases it when it
# finishes (success), or when its retries are exhausted. During Sidekiq
# retries the lock is deliberately kept, so the next hourly run doesn't pile a
# duplicate onto a job that is still going to retry.
module RefreshLock
  TTL = 7200

  @mutex  = Mutex.new
  @client = nil

  class << self
    attr_writer :client

    # `owner` is stored as the value (a job id), so a retry of the same job can
    # recognise the lock it already holds via owned_by?.
    def acquire(kind, symbol, owner: Process.pid.to_s)
      redis.call('SET', key(kind, symbol), owner.to_s, 'NX', 'EX', TTL.to_s) == 'OK'
    end

    def owned_by?(kind, symbol, owner)
      !owner.nil? && redis.call('GET', key(kind, symbol)) == owner.to_s
    end

    def release(kind, symbol)
      redis.call('DEL', key(kind, symbol))
      true
    end

    def held?(kind, symbol)
      redis.call('EXISTS', key(kind, symbol)).to_i == 1
    end

    def reset!
      @mutex.synchronize { @client = nil }
    end

    def key(kind, symbol)
      "refresh_lock:#{kind}:#{symbol.to_s.upcase}"
    end

    private

    def redis
      @mutex.synchronize do
        @client ||= RedisClient.config(url: ENV['REDIS_URL'] || 'redis://localhost:6379/2').new_client
      end
    end
  end
end
