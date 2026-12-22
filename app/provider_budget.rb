require 'redis-client'
require 'date'

# Daily call budgets for rate-capped providers, counted in Redis so every
# Sidekiq thread (and the web process) draws from the same pool.
#
#   ProviderBudget.allow?(:alpha_vantage)   # => true and counts one call, or false when spent
#
# Free-tier caps: Alpha Vantage 25/day, FMP 250/day, Tiingo ~1000/day. Limits
# sit slightly under the caps. Fails OPEN: with Redis unreachable (e.g. a
# one-off script, `make refresh-cache`) calls are allowed and the provider's
# own 429 handling applies. Disabled in the test env unless
# ENV['PROVIDER_BUDGET']=1 or a client is injected.
module ProviderBudget
  LIMITS = { alpha_vantage: 25, fmp: 240, tiingo: 950 }.freeze
  KEY_TTL = 36 * 3600 # outlives the day it counts

  @mutex  = Mutex.new
  @client = nil

  class << self
    attr_writer :client

    def allow?(provider, now: Time.now)
      return true unless enabled?
      limit = LIMITS[provider.to_sym] or return true
      key = key_for(provider, now)
      count = redis.call('INCR', key).to_i
      redis.call('EXPIRE', key, KEY_TTL) if count == 1
      count <= limit
    rescue StandardError
      true
    end

    # Calls used so far today (for the admin page / specs).
    def used(provider, now: Time.now)
      return 0 unless enabled?
      redis.call('GET', key_for(provider, now)).to_i
    rescue StandardError
      0
    end

    def reset!
      @mutex.synchronize { @client = nil }
    end

    private

    def enabled?
      return true if @client
      ENV['RACK_ENV'] != 'test' || ENV['PROVIDER_BUDGET'] == '1'
    end

    def key_for(provider, now)
      "budget:#{provider}:#{now.strftime('%Y-%m-%d')}" # local date: caps reset at local midnight
    end

    def redis
      @mutex.synchronize do
        @client ||= RedisClient.config(
          url: ENV['REDIS_URL'] || 'redis://localhost:6379/2',
          timeout: 0.25
        ).new_client
      end
    end
  end
end
