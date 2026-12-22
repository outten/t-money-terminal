require 'set'
require 'time'
require 'date'
require_relative 'market_data_service'
require_relative 'market_clock'
require_relative 'portfolio_store'
require_relative 'watchlist_store'

# RefreshTasks — the one implementation of "refresh this cached data".
#
# Shared by the Sidekiq jobs (app/jobs/*), scripts/scheduler.rb and anything else
# that wants a refresh, so cron-style and background refresh can't drift apart.
# Two halves:
#
#   * due-checks (`due_kinds`, `global_due?`): pure functions of cache ages and an
#     explicit `now`. They decide WHAT is worth refreshing, so provider free-tier
#     budgets survive a full day of hourly runs.
#   * tasks (`quote`, `profile_and_analyst`, `history`, `fundamentals`, `global`):
#     do the fetch through the existing provider waterfall. Writes go through
#     MarketDataService.store_cache / Providers::CacheStore, so each cache key
#     stays one row / one file.
#
# Tasks return true when fresh data was written and false when every provider
# failed (the last good cached value is left untouched). They never sleep:
# per-provider pacing lives in the providers' own throttles.
module RefreshTasks
  KINDS = %w[quote profile history fundamentals].freeze

  # An hourly run must not skip a quote cached a few seconds "too recently", or
  # quotes would only refresh every other hour; so "an hour old" means 55 min.
  QUOTE_MAX_AGE        = 55 * 60
  PROFILE_MAX_AGE      = 7 * 24 * 3600   # profile + analyst consensus
  FUNDAMENTALS_MAX_AGE = 24 * 3600
  GLOBAL_MAX_AGE       = 24 * 3600
  # Daily bars are final a little after the 16:00 close; wait before refetching.
  HISTORY_SETTLE       = 30 * 60

  STOOQ_INDICES = %i[sp500 nasdaq dow nikkei hang_seng dax ftse cac].freeze

  module_function

  # ---- due-checks ----------------------------------------------------------

  # Which kinds of cached data for `symbol` are due. `index` maps cache key =>
  # cached_at Time (or => [json, cached_at], which is what CacheDB#index returns).
  # The lambdas are seams for specs; defaults probe the provider file caches.
  def due_kinds(symbol, index:, now: Time.now, env: ENV, fundamentals_eligible: nil,
                file_cached_at: ->(ns, key) { Providers::CacheStore.cached_at(ns, key) },
                paywalled: ->(sym) { Providers::FmpService.paywalled?(sym) })
    sym = symbol.to_s.upcase
    due = []
    due << 'quote'        if quote_due?(cached_at(index, sym), now)
    due << 'profile'      if profile_due?(sym, index, now, env)
    due << 'history'      if history_due?(cached_at(index, "candle:#{sym}:1y"), now)
    due << 'fundamentals' if fundamentals_due?(sym, now, env, fundamentals_eligible, file_cached_at, paywalled)
    due
  end

  # Is any shared, non-symbol data (FRED macro, Stooq indices, earnings calendar) due?
  def global_due?(now: Time.now, env: ENV,
                  file_cached_at: ->(ns, key) { Providers::CacheStore.cached_at(ns, key) })
    return true if present?(env, 'FRED_API_KEY') &&
                   stale?(file_cached_at.call('fred', "obs_#{Providers::FredService.resolve(:fed_funds)}_1"), GLOBAL_MAX_AGE, now)
    return true if stale?(file_cached_at.call('stooq', 'sp500'), GLOBAL_MAX_AGE, now)
    return true if present?(env, 'FMP_API_KEY') &&
                   file_cached_at.call('fmp', earnings_cache_key(now)).nil?
    false
  end

  def quote_due?(ts, now)
    return stale?(ts, QUOTE_MAX_AGE, now) if MarketClock.open?(now)
    close = MarketClock.last_close(now)
    ts.nil? || (!close.nil? && ts < close)
  end

  def history_due?(ts, now)
    close = MarketClock.last_close(now - HISTORY_SETTLE)
    ts.nil? || (!close.nil? && ts < close)
  end

  def profile_due?(sym, index, now, env)
    finnhub = present?(env, 'FINNHUB_API_KEY')
    profile = (finnhub || MarketDataService::ETF_PROFILES.key?(sym)) &&
              stale?(cached_at(index, "profile:#{sym}"), PROFILE_MAX_AGE, now)
    analyst = finnhub && stale?(cached_at(index, "analyst:#{sym}"), PROFILE_MAX_AGE, now)
    !!(profile || analyst)
  end

  def fundamentals_due?(sym, now, env, eligible, file_cached_at, paywalled)
    return false unless present?(env, 'FMP_API_KEY')
    return false if MarketDataService::SYMBOL_TYPES[sym] == 'ETF' # ETFs have no fundamentals
    return false if eligible && !eligible.include?(sym)
    return false if paywalled.call(sym)
    stale?(file_cached_at.call('fmp', "key_metrics_#{sym}_1"), FUNDAMENTALS_MAX_AGE, now)
  end

  # Symbols FMP fundamentals are fetched for (FMP's 250/day cap rules out the
  # whole universe): portfolio + watchlist + the US region.
  def fundamentals_universe
    (PortfolioStore.symbols + WatchlistStore.read + MarketDataService::REGIONS[:us]).map { |s| s.to_s.upcase }.to_set
  end

  # ---- tasks ---------------------------------------------------------------

  def quote(symbol)
    started = Time.now
    MarketDataService.expire_live!(symbol)
    MarketDataService.quote(symbol)
    refreshed?(symbol, started)
  end

  # Company profile and analyst consensus (Finnhub; ETFs use hardcoded profiles).
  def profile_and_analyst(symbol, env: ENV)
    started = Time.now
    keys = ["profile:#{symbol}"]
    keys << "analyst:#{symbol}" if present?(env, 'FINNHUB_API_KEY')
    MarketDataService.expire_live!(*keys)
    MarketDataService.company_profile(symbol)
    MarketDataService.analyst_recommendations(symbol) if keys.size > 1
    keys.all? { |k| refreshed?(k, started) }
  end

  # All six candle periods: one Yahoo 5y call sliced locally, with the rest of
  # the historical waterfall behind it (see MarketDataService.fetch_historical).
  def history(symbol)
    started = Time.now
    key = "candle:#{symbol}:1y"
    MarketDataService.expire_live!(key)
    MarketDataService.historical(symbol, '1y')
    refreshed?(key, started)
  end

  # FMP key metrics, ratios and DCF. Provider-level 24 h caches and 402
  # tombstones mean this makes no HTTP call for fresh or paywalled symbols.
  def fundamentals(symbol)
    Providers::FmpService.key_metrics(symbol, limit: 1)
    Providers::FmpService.ratios(symbol, limit: 1)
    Providers::FmpService.dcf(symbol)
    true
  end

  # Shared data: FRED macro snapshot, Stooq indices, FMP earnings calendar.
  # `include_news` also pulls company news for portfolio + watchlist (scheduler's
  # macro tier does; the hourly job doesn't).
  def global(include_news: false, env: ENV)
    Providers::FredService.macro_snapshot if present?(env, 'FRED_API_KEY')
    STOOQ_INDICES.each { |name| Providers::StooqService.index(name) }
    Providers::FmpService.earnings_calendar(days_ahead: 14) if present?(env, 'FMP_API_KEY')
    if include_news && present?(env, 'FINNHUB_API_KEY')
      (PortfolioStore.symbols + WatchlistStore.read).uniq.each do |sym|
        Providers::NewsService.company_news(sym, days: 7, limit: 8)
      end
    end
    true
  end

  # ---- helpers -------------------------------------------------------------

  def cached_at(index, key)
    v = index[key]
    v.is_a?(Array) ? v.last : v
  end

  def stale?(ts, max_age, now)
    ts.nil? || (now - ts) >= max_age
  end

  def present?(env, name)
    v = env[name]
    !v.nil? && !v.empty?
  end

  def refreshed?(key, started)
    ts = MarketDataService.cache_info_for(key)[:cached_at]
    !ts.nil? && ts >= started
  end

  def earnings_cache_key(now)
    from = now.to_date
    "earnings-calendar_#{from}_#{from + 14}"
  end
end
