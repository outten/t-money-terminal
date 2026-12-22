require 'sidekiq'
require 'sidekiq/throttled'
require_relative 'refresh_lock'
require_relative '../refresh_tasks'
require_relative '../market_clock'
require_relative '../alert_checker'

# Shared cap for jobs that mostly wait on slow, rate-limited providers
# (Polygon's 13 s throttle, Yahoo backoffs, FMP). Leaves >= 7 of the 10 worker
# threads free for quotes. Must be registered before the job classes load.
Sidekiq::Throttled::Registry.add(:slow_providers, concurrency: { limit: 3 })

# One refresh job per (kind, symbol). Subclasses set KIND and implement #run.
# Lock handling: see RefreshLock.
class RefreshJobBase
  include Sidekiq::Job
  sidekiq_options retry: 3

  def self.inherited(sub)
    super
    sub.sidekiq_options retry: 3
    sub.sidekiq_retries_exhausted do |msg, _error|
      RefreshLock.release(sub::KIND, msg['args'].first)
    end
  end

  def perform(symbol)
    ok = run(symbol)
    Sidekiq.logger.warn("#{self.class.name} #{symbol}: provider returned no fresh data, existing cache kept") unless ok
    RefreshLock.release(self.class::KIND, symbol) # success (even "no new data"); raises skip this and retry
  end
end

class RefreshQuoteJob < RefreshJobBase
  KIND = 'quote'.freeze
  sidekiq_options queue: 'fast'
  def run(symbol) = RefreshTasks.quote(symbol)
end

class RefreshProfileJob < RefreshJobBase
  KIND = 'profile'.freeze
  sidekiq_options queue: 'fast'
  def run(symbol) = RefreshTasks.profile_and_analyst(symbol)
end

class RefreshHistoryJob < RefreshJobBase
  KIND = 'history'.freeze
  include Sidekiq::Throttled::Job
  sidekiq_options queue: 'slow'
  sidekiq_throttle_as :slow_providers
  def run(symbol) = RefreshTasks.history(symbol)
end

class RefreshFundamentalsJob < RefreshJobBase
  KIND = 'fundamentals'.freeze
  include Sidekiq::Throttled::Job
  sidekiq_options queue: 'slow'
  sidekiq_throttle_as :slow_providers
  def run(symbol) = RefreshTasks.fundamentals(symbol)
end

# Shared, non-symbol data: FRED macro, Stooq indices, FMP earnings calendar.
class RefreshGlobalJob
  include Sidekiq::Job
  sidekiq_options queue: 'fast', retry: 3
  KIND = 'global'.freeze
  LOCK_SYMBOL = 'all'.freeze

  sidekiq_retries_exhausted { |_msg, _e| RefreshLock.release(KIND, LOCK_SYMBOL) }

  def perform
    RefreshTasks.global
    RefreshLock.release(KIND, LOCK_SYMBOL)
  end
end

# Cron entry point (top of every hour, Mon-Fri ET): works out what's due and
# fans out one job per (symbol, kind).
class HourlyRefreshJob
  include Sidekiq::Job
  sidekiq_options queue: 'fast', retry: 0

  JOBS = {
    'quote'        => RefreshQuoteJob,
    'profile'      => RefreshProfileJob,
    'history'      => RefreshHistoryJob,
    'fundamentals' => RefreshFundamentalsJob
  }.freeze

  def perform
    summary = self.class.plan_and_enqueue
    Sidekiq.logger.info("HourlyRefreshJob #{summary.inspect}")
    summary
  end

  def self.plan_and_enqueue(now: Time.now)
    db      = MarketDataService.cache_db
    index   = db ? db.index : {}
    symbols = RefreshUniverse.symbols
    eligible = RefreshTasks.fundamentals_universe
    enqueued = Hash.new(0)
    locked = 0

    symbols.each do |sym|
      RefreshTasks.due_kinds(sym, index: index, now: now, fundamentals_eligible: eligible).each do |kind|
        if RefreshLock.acquire(kind, sym)
          JOBS.fetch(kind).perform_async(sym)
          enqueued[kind] += 1
        else
          locked += 1
        end
      end
    end

    if RefreshTasks.global_due?(now: now)
      if RefreshLock.acquire(RefreshGlobalJob::KIND, RefreshGlobalJob::LOCK_SYMBOL)
        RefreshGlobalJob.perform_async
        enqueued['global'] += 1
      else
        locked += 1
      end
    end

    { symbols: symbols.size, enqueued: enqueued.to_h, skipped_locked: locked }
  end
end

# Price alerts, every 15 minutes during the cash session (cron hours 9-16 ET are
# coarser than 09:30-16:00, so the job gates itself). The lock keeps runs from
# overlapping; the job releases it on success or when retries are exhausted.
class CheckAlertsJob
  include Sidekiq::Job
  sidekiq_options queue: 'fast', retry: 2
  KIND = 'alerts'.freeze
  LOCK_SYMBOL = 'all'.freeze

  sidekiq_retries_exhausted { |_msg, _e| RefreshLock.release(KIND, LOCK_SYMBOL) }

  def perform
    return :outside_session unless MarketClock.open?
    # jid is stable across retries, so a retry recognises its own lock.
    return :locked unless RefreshLock.acquire(KIND, LOCK_SYMBOL, owner: jid) ||
                          RefreshLock.owned_by?(KIND, LOCK_SYMBOL, jid)

    summary = AlertChecker.run(fresh: true)
    RefreshLock.release(KIND, LOCK_SYMBOL)
    summary
  end
end
