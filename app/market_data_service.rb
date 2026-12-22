require 'dotenv'
Dotenv.load(
  File.expand_path('../../.env', __FILE__),
  File.expand_path('../../.credentials', __FILE__)
)
require 'net/http'
require 'json'
require 'time'
require 'fileutils'
require 'monitor'
require_relative 'health_registry'
require_relative 'providers'
require_relative 'import_snapshot_store'
require_relative 'cache_db'
require_relative 'cache_importer'
require_relative 'provider_budget'

class MarketDataService
  CACHE_TTL          = 3600       # 1 hour during US market hours (09:30–16:00 ET, M-F)
  CACHE_TTL_CLOSED   = 12 * 3600  # 12 hours when the market is closed (overnight, weekends, holidays)
  # Note: the 12h closed-market TTL means a Friday 4pm prime stays valid all
  # weekend, and an evening prime survives until late next morning. Feed
  # fresh broker exports nightly via `make scheduler` if longer windows worry
  # you — explicit imports always re-prime regardless of TTL.
  CACHE_DIR = File.expand_path('../../data/cache', __FILE__).freeze
  # SQLite store for this service's cache (see app/cache_db.rb). Override
  # with ENV['MARKET_CACHE_DB'] — specs point it at a temp file.
  CACHE_DB  = File.join(CACHE_DIR, 'market_cache.sqlite3').freeze

  # Pre-SQLite JSON caches. Read once, on first boot against an empty
  # database, by migrate_legacy_json! — never written.
  CACHE_FILE            = File.join(CACHE_DIR, 'market_cache.json').freeze
  LEGACY_CACHE_FILE     = File.expand_path('../../.cache/market_cache.json', __FILE__).freeze
  LEGACY_TMP_CACHE_FILE = File.expand_path('../../tmp/market_cache.json', __FILE__).freeze
  LEGACY_HIERARCHICAL_DIRS = {
    'quotes' => 'quote', 'historical' => 'candle',
    'analyst' => 'analyst', 'profiles' => 'profile'
  }.freeze

  REGIONS = {
    us:     %w[SPY QQQ AAPL MSFT GOOGL AMZN NVDA JPM],
    japan:  %w[EWJ TM SONY],
    europe: %w[VGK ASML SAP BP]
  }.freeze

  REGION_LABEL = { us: 'US', japan: 'Japan', europe: 'Europe' }.freeze

  # Known ETF/fund symbols — hardcoded type takes precedence over API data
  SYMBOL_TYPES = {
    'SPY' => 'ETF',
    'QQQ' => 'ETF',
    'EWJ' => 'ETF',
    'VGK' => 'ETF'
  }.freeze

  ETF_PROFILES = {
    'SPY' => { name: 'SPDR S&P 500 ETF Trust', description: 'Tracks the S&P 500 index, representing 500 of the largest U.S. publicly traded companies. Managed by State Street Global Advisors.', exchange: 'NYSE Arca', industry: 'ETF — U.S. Large Blend', ticker: 'SPY' },
    'QQQ' => { name: 'Invesco QQQ Trust', description: 'Tracks the Nasdaq-100 Index, providing exposure to 100 of the largest non-financial companies listed on the Nasdaq. Managed by Invesco.', exchange: 'Nasdaq', industry: 'ETF — U.S. Tech Large Blend', ticker: 'QQQ' },
    'EWJ' => { name: 'iShares MSCI Japan ETF', description: 'Tracks the MSCI Japan Index, providing broad exposure to large and mid-cap Japanese equities. Managed by BlackRock.', exchange: 'NYSE Arca', industry: 'ETF — Japan Equities', ticker: 'EWJ' },
    'VGK' => { name: 'Vanguard FTSE Europe ETF', description: 'Tracks the FTSE Developed Europe All Cap Index, providing exposure to stocks in major European markets. Managed by Vanguard.', exchange: 'NYSE Arca', industry: 'ETF — Europe Equities', ticker: 'VGK' }
  }.freeze

  YAHOO_RANGE_MAP = {
    '1d'  => { range: '1d',  interval: '5m'  },
    '1m'  => { range: '1mo', interval: '1d'  },
    '3m'  => { range: '3mo', interval: '1d'  },
    'ytd' => { range: 'ytd', interval: '1wk' },
    '1y'  => { range: '1y',  interval: '1wk' },
    '5y'  => { range: '5y',  interval: '1mo' }
  }.freeze

  MOCK_PRICES = {
    'SPY'  => { price: '520.00', change: '+1.2%', volume: '82000000' },
    'QQQ'  => { price: '448.50', change: '+1.0%', volume: '45000000' },
    'AAPL' => { price: '185.50', change: '-0.5%', volume: '55000000' },
    'MSFT' => { price: '415.75', change: '+0.8%', volume: '22000000' },
    'GOOGL' => { price: '170.20', change: '+0.4%', volume: '24000000' },
    'AMZN' => { price: '200.10', change: '+0.9%', volume: '35000000' },
    'NVDA' => { price: '875.00', change: '+2.1%', volume: '48000000' },
    'JPM'  => { price: '210.30', change: '+0.3%', volume: '10000000' },
    'EWJ'  => { price: '72.10',  change: '+0.3%', volume: '4500000' },
    'TM'   => { price: '198.40', change: '-0.2%', volume: '1200000' },
    'SONY' => { price: '21.00',  change: '+0.5%', volume: '900000' },
    'VGK'  => { price: '69.40',  change: '+0.6%', volume: '2100000' },
    'ASML' => { price: '768.50', change: '+1.3%', volume: '800000' },
    'SAP'  => { price: '218.90', change: '+0.2%', volume: '1100000' },
    'BP'   => { price: '37.80',  change: '-0.4%', volume: '7500000' }
  }.freeze

  # Guards mutation of the in-memory cache: Sidekiq runs 10 threads in one
  # process and the web server's sync filter merges rows in from the DB.
  CACHE_LOCK = Monitor.new
  SYNC_INTERVAL = 15 # seconds between DB syncs from the web process

  @cache            = {}
  @cache_timestamp  = nil
  @persistent_cache = {}  # survives bust_cache! — last known good values
  @cache_timestamps = {}  # per-key timestamp of last successful fetch
  @yahoo_crumb            = nil
  @yahoo_cookie           = nil
  @yahoo_crumb_fetched_at = nil
  @yahoo_rate_limited_until = nil
  @tiingo_quote_rate_limited_until = nil
  @tiingo_hist_rate_limited_until  = nil
  @av_quote_rate_limited_until     = nil

  class << self
    def cache_fresh?
      @cache_timestamp && (Time.now - @cache_timestamp) < effective_ttl
    end

    def cache_entry_fresh?(key)
      ts = @cache_timestamps[key]
      ts && (Time.now - ts) < effective_ttl
    end

    # CACHE_TTL during market hours, CACHE_TTL_CLOSED otherwise. Picked at
    # check time so a quote primed pre-close stays valid through the entire
    # off-hours window without re-fetching.
    def effective_ttl
      market_open? ? CACHE_TTL : CACHE_TTL_CLOSED
    end

    # US equities cash session: 09:30–16:00 ET, Mon–Fri. Approximated by
    # converting the current UTC time with a fixed -5 hour offset (EST). The
    # one-hour error window during DST is acceptable — a quote that's
    # "stale" 30 minutes before open or after close just gets refreshed on
    # next provider call. Override via ENV['MARKET_OPEN'] for tests.
    def market_open?
      override = ENV['MARKET_OPEN']
      return override == '1' || override.to_s.downcase == 'true' unless override.nil? || override.empty?

      t = Time.now.utc - (5 * 3600)
      return false if t.saturday? || t.sunday?
      hour_minute = t.hour * 60 + t.min
      hour_minute.between?(9 * 60 + 30, 16 * 60)
    end

    def read_live_cache(key)
      value = @cache[key]
      return nil unless value

      return value if cache_entry_fresh?(key)

      # Expired live entry: drop it so the caller refetches and can fall back to persistent cache.
      @cache.delete(key)
      nil
    end

    def bust_cache!
      CACHE_LOCK.synchronize do
        @cache           = {}
        @cache_timestamp = nil
      end
      # @persistent_cache and @cache_timestamps are intentionally preserved
    end

    # Full reset — wipes all caches including persistent fallback. Use in tests only.
    def clear_all_caches!
      CACHE_LOCK.synchronize do
        @cache            = {}
        @cache_timestamp  = nil
        @persistent_cache = {}
        @cache_timestamps = {}
        @sync_high_water  = nil
        @last_sync_at     = nil
      end
      @yahoo_crumb      = nil
      @yahoo_cookie     = nil
      @yahoo_crumb_fetched_at = nil
      @yahoo_rate_limited_until = nil
      @tiingo_quote_rate_limited_until = nil
      @tiingo_hist_rate_limited_until  = nil
      @av_quote_rate_limited_until     = nil
      # Only touches the configured database. In the test env that's nil
      # unless MARKET_CACHE_DB points at a temp file, so specs can't wipe
      # the dev's real cache (the old JSON version deleted data/cache/*).
      cache_db&.clear!
    rescue StandardError
      nil
    end

    # Bust all cache entries for a single symbol (live + persistent + disk).
    def bust_cache_for_symbol!(symbol)
      keys_to_clear = [symbol, "analyst:#{symbol}", "profile:#{symbol}"] +
                      YAHOO_RANGE_MAP.keys.map { |p| "candle:#{symbol}:#{p}" }
      CACHE_LOCK.synchronize do
        keys_to_clear.each do |k|
          @cache.delete(k)
          @persistent_cache.delete(k)
          @cache_timestamps.delete(k)
        end
      end
      delete_persisted(keys_to_clear)
      # If all live-cache entries are gone reset the global timestamp
      @cache_timestamp = nil if @cache.empty?
    end

    # Narrower bust — only the candle (historical) keys for a symbol. Used by
    # broker imports, which want to invalidate historicals without clobbering
    # the quote cache they're about to prime, and without dropping
    # analyst/profile caches that don't change just because a position did.
    def bust_historical_for_symbol!(symbol)
      keys = YAHOO_RANGE_MAP.keys.map { |period| "candle:#{symbol}:#{period}" }
      CACHE_LOCK.synchronize do
        keys.each do |key|
          @cache.delete(key)
          @persistent_cache.delete(key)
          @cache_timestamps.delete(key)
        end
      end
      delete_persisted(keys)
    end

    # Live-only refresh for a symbol.
    # Keeps persistent cache/timestamps so historical pages still have fallback data
    # if providers are temporarily rate-limited.
    def refresh_symbol_live_cache!(symbol)
      keys_to_clear = [symbol, "analyst:#{symbol}", "profile:#{symbol}"] +
                      YAHOO_RANGE_MAP.keys.map { |p| "candle:#{symbol}:#{p}" }
      keys_to_clear.each { |k| @cache.delete(k) }
      @cache_timestamp = nil if @cache.empty?
    end

    # Drops keys from the live cache only (persistent fallback and the
    # SQLite row stay), so the next fetch for them hits providers.
    # Used by RefreshTasks to force a refresh of data that is still "fresh"
    # by TTL but due by the hourly schedule.
    def expire_live!(*keys)
      CACHE_LOCK.synchronize do
        keys.flatten.each { |k| @cache.delete(k) }
        @cache_timestamp = nil if @cache.empty?
      end
    end

    # Returns { cached_at: Time|nil, is_stale: bool }
    # is_stale is true when live cache is empty but persistent (stale) data exists
    def cache_info_for(key)
      live = read_live_cache(key)
      {
        cached_at: @cache_timestamps[key],
        is_stale:  live.nil? && !@persistent_cache[key].nil?
      }
    end

    # Returns an array of hashes describing every known cache entry:
    #   { key:, type:, symbol:, period:, cached_at:, is_stale:, size: }
    def cache_summary
      all_keys = (@cache.keys + @persistent_cache.keys).uniq
      all_keys.map do |key|
        type, symbol, period = _parse_cache_key(key)
        entry    = @cache[key] || @persistent_cache[key]
        ts       = @cache_timestamps[key]
        stale    = (!cache_entry_fresh?(key) || @cache[key].nil?) && !@persistent_cache[key].nil?
        size     = case entry
                   when Array then entry.length
                   when Hash  then entry.keys.length
                   else            1
                   end
        { key: key, type: type, symbol: symbol, period: period,
          cached_at: ts, is_stale: stale, size: size }
      end.sort_by { |e| e[:key] }
    end

    def quote(symbol)
      fetch_quote(symbol)
    end

    # Strictly cache-only quote read — no TTL gating, no provider waterfall.
    # Returns the freshest available cached value: live cache first (regardless
    # of age), persistent cache next, then the latest broker import snapshot.
    # Returns nil only if the symbol has never been quoted or imported.
    #
    # Used by hot render paths (e.g. /portfolio) that should never trigger
    # a network round-trip. The contract: imports + the scheduler + the
    # explicit /analysis :symbol view are the only network events; page
    # renders display whatever was cached at the last update.
    def quote_cached(symbol)
      sym = symbol.to_s
      @cache[sym] || @persistent_cache[sym] || build_quote_from_snapshot(sym)
    end

    # Cache-only historical read — same contract as `quote_cached` but for
    # candle bars. Returns whatever's in the live or persistent cache (any
    # age) without firing the provider waterfall. Returns nil if no bars
    # are cached. Used by Analytics::Benchmark on /portfolio render.
    def historical_cached(symbol, period = '1y')
      key = "candle:#{symbol}:#{period}"
      @cache[key] || @persistent_cache[key]
    end

    # Seed the quote cache directly with externally-supplied data (e.g. a
    # broker CSV import). Stores in both live and persistent caches so the
    # next render is instant regardless of upstream provider state. Mirrors
    # the Alpha-Vantage-style key shape used elsewhere.
    def prime_quote!(symbol, price:, change_pct: nil, volume: 0)
      sym = symbol.to_s.upcase
      payload = {
        '05. price'          => price.to_s,
        '10. change percent' => change_pct.nil? ? '0%' : "#{change_pct}%",
        '06. volume'         => volume.to_s
      }
      store_cache(sym, payload)
      payload
    end

    def analyst_recommendations(symbol)
      fetch_analyst_recommendations(symbol)
    end

    # Network-free read of the analyst cache. Returns the cached hash if
    # present (live or persistent), nil otherwise. Used by /portfolio so
    # signal_for can render BUY/HOLD/SELL pills without firing a Finnhub
    # request per row. The import + scheduler are the network events; page
    # renders are read-only.
    def analyst_cached(symbol)
      key = "analyst:#{symbol}"
      read_live_cache(key) || @persistent_cache[key]
    end

    def company_profile(symbol)
      fetch_company_profile(symbol)
    end

    def historical(symbol, period = '1y')
      fetch_historical(symbol, period)
    end

    # Fetch all historical periods for a symbol efficiently.
    # Tiingo: one call fetching 5y of daily data, sliced into all 6 period caches.
    # Falls back to a single AV TIME_SERIES_WEEKLY call sliced the same way.
    # Returns a hash { period => points_array_or_nil } for each period.
    # Used by the refresh script.
    def prefetch_all_historical(symbol)
      # Yahoo primary: one 5y monthly call gives data to slice all periods locally
      yahoo_5y = fetch_historical_from_yahoo(symbol, YAHOO_RANGE_MAP['5y'])
      if yahoo_5y && !yahoo_5y.empty?
        today   = Date.today
        cutoffs = {
          '1d'  => today - 1,
          '1m'  => today - 30,
          '3m'  => today - 90,
          'ytd' => Date.new(today.year, 1, 1),
          '1y'  => today - 365,
          '5y'  => today - (5 * 365)
        }
        results = {}
        cutoffs.each do |period, cutoff|
          points = yahoo_5y.select { |p| Date.parse(p[:date]) >= cutoff }
          if points.any?
            store_cache("candle:#{symbol}:#{period}", points)
            results[period] = points
          else
            results[period] = nil
          end
        end
        return results if results.values.any?
      end

      # FMP free-tier historical: one call returns ~5y of daily EOD closes.
      # Shape: [{ symbol, date: 'YYYY-MM-DD', price, volume }] (newest first).
      if ENV['FMP_API_KEY'] && !ENV['FMP_API_KEY'].empty?
        fmp_points = fetch_fmp_historical_full(symbol)
        if fmp_points && !fmp_points.empty?
          today = Date.today
          cutoffs = {
            '1d'  => today - 1,
            '1m'  => today - 30,
            '3m'  => today - 90,
            'ytd' => Date.new(today.year, 1, 1),
            '1y'  => today - 365,
            '5y'  => today - (5 * 365)
          }
          results = {}
          cutoffs.each do |period, cutoff|
            points = fmp_points.select { |p| Date.parse(p[:date]) >= cutoff }
            if points.any?
              store_cache("candle:#{symbol}:#{period}", points)
              results[period] = points
            else
              results[period] = nil
            end
          end
          return results if results.values.any?
        end
      end

      # Polygon free tier — universal coverage of US tickers, including ones
      # FMP paywalls (CMCSA, BRK.B, smaller-caps). 2-year window cap per call,
      # so we slice all periods <= 2y from a single fetch.
      if ENV['POLYGON_API_KEY'] && !ENV['POLYGON_API_KEY'].empty?
        today    = Date.today
        from     = (today - (366 * 2)).to_s
        polygon_raw = Providers::PolygonService.daily_aggregates(symbol, from: from, to: today.to_s)
        if polygon_raw.is_a?(Array) && !polygon_raw.empty?
          polygon_points = polygon_raw.map do |bar|
            close = bar['close'].to_f
            {
              date:      bar['date'],
              open:      bar['open']&.to_f&.round(2),
              high:      bar['high']&.to_f&.round(2),
              low:       bar['low']&.to_f&.round(2),
              close:     close.round(2),
              adj_close: close.round(4),
              volume:    bar['volume']&.to_i
            }
          end.sort_by { |p| p[:date] }

          cutoffs = {
            '1d'  => today - 1,
            '1m'  => today - 30,
            '3m'  => today - 90,
            'ytd' => Date.new(today.year, 1, 1),
            '1y'  => today - 365,
            '5y'  => today - (5 * 365)
          }
          results = {}
          cutoffs.each do |period, cutoff|
            points = polygon_points.select { |p| Date.parse(p[:date]) >= cutoff }
            if points.any?
              store_cache("candle:#{symbol}:#{period}", points)
              results[period] = points
            else
              results[period] = nil
            end
          end
          return results if results.values.any?
        end
      end

      # Tiingo: one call for 5y of daily EOD data, slice into all periods locally
      if ENV['TIINGO_API_KEY'] && (!@tiingo_hist_rate_limited_until || Time.now >= @tiingo_hist_rate_limited_until) &&
         ProviderBudget.allow?(:tiingo)
        api_key    = ENV['TIINGO_API_KEY']
        start_date = Date.today - (5 * 366)
        url = URI("https://api.tiingo.com/tiingo/daily/#{symbol}/prices" \
                  "?startDate=#{start_date}&resampleFreq=daily&token=#{api_key}")
        req = Net::HTTP::Get.new(url)
        req['Content-Type'] = 'application/json'
        res = Net::HTTP.start(url.host, url.port, use_ssl: true, read_timeout: 15, open_timeout: 5) { |http| http.request(req) }

        if res.is_a?(Net::HTTPSuccess)
          data = JSON.parse(res.body)
          if data.is_a?(Array) && !data.empty?
            all_points = data.filter_map { |row|
              date  = row['date']&.slice(0, 10)
              close = row['close'] || row['adjClose']
              next unless date && close
              {
                date:      date,
                open:      (row['open']   || row['adjOpen'])&.to_f&.round(2),
                high:      (row['high']   || row['adjHigh'])&.to_f&.round(2),
                low:       (row['low']    || row['adjLow'])&.to_f&.round(2),
                close:     close.to_f.round(2),
                adj_close: row['adjClose']&.to_f&.round(4),
                volume:    (row['volume'] || row['adjVolume'])&.to_i
              }
            }.sort_by { |p| p[:date] }

            today   = Date.today
            cutoffs = {
              '1d'  => today - 1,
              '1m'  => today - 30,
              '3m'  => today - 90,
              'ytd' => Date.new(today.year, 1, 1),
              '1y'  => today - 365,
              '5y'  => today - (5 * 365)
            }

            results = {}
            cutoffs.each do |period, cutoff|
              points = all_points.select { |p| Date.parse(p[:date]) >= cutoff }
              if points.any?
                store_cache("candle:#{symbol}:#{period}", points)
                results[period] = points
              else
                results[period] = nil
              end
            end
            return results if results.values.any?
          end
        else
          if res.code == '429'
            @tiingo_hist_rate_limited_until = Time.now + 900
            warn "[MarketDataService] Tiingo historical rate limited for #{symbol}" unless test_env?
          else
            warn "[MarketDataService] Tiingo prefetch returned HTTP #{res.code} for #{symbol}" unless test_env?
          end
        end
      end

      # Fall back to single AV TIME_SERIES_WEEKLY call
      api_key = ENV['ALPHA_VANTAGE_API_KEY']
      return {} unless api_key

      url  = URI("https://www.alphavantage.co/query?function=TIME_SERIES_WEEKLY&symbol=#{symbol}&apikey=#{api_key}")
      res  = Net::HTTP.get_response(url)
      data = JSON.parse(res.body)

      series = data['Weekly Time Series']
      return { rate_limited: data.key?('Information') || data.key?('Note') } unless series && !series.empty?

      all_points = series.map { |date, vals|
        {
          date:   date,
          open:   vals['1. open']&.to_f&.round(2),
          high:   vals['2. high']&.to_f&.round(2),
          low:    vals['3. low']&.to_f&.round(2),
          close:  vals['4. close'].to_f.round(2),
          volume: vals['5. volume']&.to_i
        }
      }.sort_by { |p| p[:date] }

      today   = Date.today
      cutoffs = {
        '1d'  => today - 1,
        '1m'  => today - 30,
        '3m'  => today - 90,
        'ytd' => Date.new(today.year, 1, 1),
        '1y'  => today - 365,
        '5y'  => today - (5 * 365)
      }

      results = {}
      cutoffs.each do |period, cutoff|
        key    = "candle:#{symbol}:#{period}"
        points = all_points.select { |p| Date.parse(p[:date]) >= cutoff }
        if points.any?
          store_cache(key, points)
          results[period] = points
        else
          results[period] = nil
        end
      end
      results
    rescue StandardError => e
      warn "[MarketDataService] prefetch_all_historical failed for #{symbol}: #{e.message}"
      {}
    end

    def symbol_type(symbol)
      return SYMBOL_TYPES[symbol] if SYMBOL_TYPES.key?(symbol)

      # Fall back to cached Finnhub profile type field (no extra API call)
      profile = @cache["profile:#{symbol}"] || @persistent_cache["profile:#{symbol}"]
      if profile && profile[:finnhub_type]
        type_map = { 'EQS' => 'Equity', 'ETF' => 'ETF', 'ADR' => 'ADR', 'FUND' => 'Fund' }
        return type_map[profile[:finnhub_type]] || profile[:finnhub_type]
      end

      'Equity'
    end

    def region(name)
      symbols = REGIONS[name] || []
      quotes = symbols.map { |s| enrich_quote(s, REGION_LABEL[name]) }
      stale = !cache_fresh?
      { quotes: quotes, stale: stale, updated_at: @cache_timestamp&.iso8601 || 'N/A' }
    end

    def summary
      all_quotes = REGIONS.flat_map do |name, symbols|
        symbols.map { |s| enrich_quote(s, REGION_LABEL[name]) }
      end
      { quotes: all_quotes }
    end

    private

    def enrich_quote(symbol, region)
      data = fetch_quote(symbol)
      price  = data['05. price']          || data[:price]  || MOCK_PRICES.dig(symbol, :price)  || 'N/A'
      change = data['10. change percent'] || data[:change] || MOCK_PRICES.dig(symbol, :change) || 'N/A'
      volume = data['06. volume']         || data[:volume] || MOCK_PRICES.dig(symbol, :volume) || 'N/A'
      signal = begin; RecommendationService.signal_for(symbol); rescue; 'HOLD'; end
      type   = symbol_type(symbol)
      { symbol: symbol, region: region, price: price, change: change, volume: volume, signal: signal, type: type }
    end

    def fetch_quote(symbol)
      cached = read_live_cache(symbol)
      return cached if cached

      result = try_providers(symbol)

      if result
        store_cache(symbol, result)
        @cache_timestamp = Time.now
        return result
      end

      if @persistent_cache[symbol]
        warn "[MarketDataService] All providers failed for #{symbol} — serving stale cache" unless test_env?
        return @persistent_cache[symbol]
      end

      # Final fallback: the latest broker import snapshot has a price for this
      # symbol from the user's last sync. Better than mock data (which is
      # invented), and exactly the right answer when providers are all
      # throttled/paywalled and the user just imported.
      snapshot_quote = build_quote_from_snapshot(symbol)
      if snapshot_quote
        warn "[MarketDataService] All providers failed for #{symbol} — serving from broker snapshot" unless test_env?
        store_cache(symbol, snapshot_quote)
        return snapshot_quote
      end

      warn "[MarketDataService] All providers failed for #{symbol} — using mock data" unless test_env?
      MOCK_PRICES[symbol] || { price: 'N/A', change: 'N/A', volume: 'N/A' }
    end

    # Lookup the most recent broker snapshot for `symbol` and shape it into
    # the AV-style quote hash the rest of the app expects. Returns nil when
    # ImportSnapshotStore has nothing for this symbol or the snapshot row
    # lacks a usable price.
    def build_quote_from_snapshot(symbol)
      return nil unless defined?(ImportSnapshotStore)
      bp = ImportSnapshotStore.find_position(symbol, source: 'fidelity')
      return nil unless bp.is_a?(Hash)
      price = bp['last_price']
      return nil if price.nil? || price.to_f <= 0
      {
        '05. price'          => price.to_s,
        '10. change percent' => "#{bp['day_change_pct'] || 0}%",
        '06. volume'         => '0'
      }
    end

    def try_providers(symbol)
      providers = [
        [:fetch_from_tiingo_quote,  'Tiingo',        'tiingo_quote'],
        [:fetch_from_alpha_vantage, 'Alpha Vantage', 'alpha_vantage_quote'],
        [:fetch_from_finnhub,       'Finnhub',       'finnhub_quote'],
        [:fetch_from_yahoo,         'Yahoo Finance', 'yahoo_quote']
      ]

      providers.each do |method_name, label, slug|
        begin
          result = HealthRegistry.measure(slug, reason_on_nil: 'empty_or_rate_limited') do
            send(method_name, symbol)
          end
          return result if result && !result.empty?
          # nil means provider skipped/rate-limited; only warn on genuinely empty responses
          warn "[MarketDataService] #{label} returned empty for #{symbol} — trying next provider" if result == {} && !test_env?
        rescue StandardError => e
          warn "[MarketDataService] #{label} failed for #{symbol} (#{e.class}: #{e.message}) — trying next provider" unless test_env?
        end
      end

      nil
    end

    def fetch_from_tiingo_quote(symbol)
      if @tiingo_quote_rate_limited_until && Time.now < @tiingo_quote_rate_limited_until
        return nil
      end

      api_key = ENV['TIINGO_API_KEY']
      return nil unless api_key
      return nil unless ProviderBudget.allow?(:tiingo)

      # Request the last ~7 calendar days of EOD bars so we have at least 2
      # trading sessions to compute the day-over-day change_pct. Without
      # `startDate`, Tiingo returns ONLY the most recent EOD bar — that
      # caused a long-standing bug where every Tiingo-sourced quote on
      # /dashboard's watchlist showed 0.00% (data[-2] was nil so prev_close
      # collapsed to close). 7 days clears 3-day weekends + market holidays.
      start_date = (Date.today - 7).iso8601
      url = URI("https://api.tiingo.com/tiingo/daily/#{symbol}/prices?startDate=#{start_date}&token=#{api_key}")
      req = Net::HTTP::Get.new(url)
      req['Content-Type'] = 'application/json'
      res = Net::HTTP.start(url.host, url.port, use_ssl: true, read_timeout: 10, open_timeout: 5) { |http| http.request(req) }

      if res.is_a?(Net::HTTPTooManyRequests)
        @tiingo_quote_rate_limited_until = Time.now + 900
        warn "[MarketDataService] Tiingo quote rate limited for #{symbol}" unless test_env?
        return nil
      end

      return nil unless res.is_a?(Net::HTTPSuccess)

      data = JSON.parse(res.body)
      return nil unless data.is_a?(Array) && !data.empty?

      row = data.last
      close   = row['close'] || row['adjClose']
      high    = row['high'] || row['adjHigh']
      low     = row['low'] || row['adjLow']
      open    = row['open'] || row['adjOpen']
      volume  = row['volume'] || row['adjVolume'] || 0
      return nil unless close && close != 0

      change_pct = change_pct_from_tiingo_bars(data)

      {
        '05. price'          => close.to_s,
        '10. change percent' => "#{change_pct}%",
        '06. volume'         => volume.to_s,
        '02. open'           => open.to_s,
        '03. high'           => high.to_s,
        '04. low'            => low.to_s
      }
    rescue StandardError => e
      warn "[MarketDataService] Tiingo quote fetch failed for #{symbol}: #{e.message}" unless test_env?
      nil
    end

    # Extracted so the prev-close logic can be tested without HTTP. Returns
    # 0 when the array doesn't carry at least two usable bars OR when the
    # prior close is zero — both edge cases that previously masked the
    # underlying "only one bar" data shape.
    def change_pct_from_tiingo_bars(bars)
      return 0 unless bars.is_a?(Array) && bars.length >= 2
      current  = (bars.last['close']  || bars.last['adjClose']).to_f
      previous = (bars[-2]['close']   || bars[-2]['adjClose']).to_f
      return 0 if previous.zero?
      ((current - previous) / previous * 100).round(4)
    end

    def fetch_from_alpha_vantage(symbol)
      if @av_quote_rate_limited_until && Time.now < @av_quote_rate_limited_until
        return nil
      end

      api_key = ENV['ALPHA_VANTAGE_API_KEY']
      unless api_key
        warn "[MarketDataService] ALPHA_VANTAGE_API_KEY is not set — skipping Alpha Vantage for #{symbol}" unless test_env?
        return nil
      end
      return nil unless ProviderBudget.allow?(:alpha_vantage)

      url  = URI("https://www.alphavantage.co/query?function=GLOBAL_QUOTE&symbol=#{symbol}&apikey=#{api_key}")
      res  = Net::HTTP.get_response(url)
      body = JSON.parse(res.body)

      if body.key?('Information') || body.key?('Note')
        @av_quote_rate_limited_until = Time.now + 3600
        warn "[MarketDataService] Alpha Vantage rate limited for #{symbol}" unless test_env?
        return nil
      end

      data = body['Global Quote']
      (data && !data.empty?) ? data : nil
    end

    def fetch_from_finnhub(symbol)
      api_key = ENV['FINNHUB_API_KEY']
      return nil unless api_key

      url  = URI("https://finnhub.io/api/v1/quote?symbol=#{symbol}&token=#{api_key}")
      res  = Net::HTTP.get_response(url)
      data = JSON.parse(res.body)

      return nil unless data['c'] && data['c'] != 0

      {
        '05. price'          => data['c'].to_s,
        '10. change percent' => "#{data['dp']}%",
        '06. volume'         => (data['v'] || 0).to_s
      }
    end

    def fetch_from_yahoo(symbol)
      url = URI("https://query1.finance.yahoo.com/v8/finance/chart/#{symbol}")
      req = Net::HTTP::Get.new(url)
      req['User-Agent'] = 'Mozilla/5.0'

      res  = Net::HTTP.start(url.host, url.port, use_ssl: true) { |http| http.request(req) }
      meta = JSON.parse(res.body).dig('chart', 'result', 0, 'meta')

      return nil unless meta && meta['regularMarketPrice']

      {
        '05. price'          => meta['regularMarketPrice'].to_s,
        '10. change percent' => "#{meta['regularMarketChangePercent']&.round(4)}%",
        '06. volume'         => (meta['regularMarketVolume'] || 0).to_s
      }
    end

    def test_env?
      ENV['RACK_ENV'] == 'test'
    end

    # Store value in both live cache and persistent fallback cache, and
    # persist just this one entry (single-row UPSERT — see CacheDB).
    def store_cache(key, value)
      now = Time.now
      CACHE_LOCK.synchronize do
        @cache[key]            = value
        @persistent_cache[key] = value
        @cache_timestamps[key] = now
      end
      persist_entry(key, value, now)
    end

    def fetch_analyst_recommendations(symbol)
      key = "analyst:#{symbol}"
      cached = read_live_cache(key)
      return cached if cached

      api_key = ENV['FINNHUB_API_KEY']
      unless api_key
        return @persistent_cache[key]
      end

      result = HealthRegistry.measure('finnhub_analyst', reason_on_nil: 'empty_response') do
        url  = URI("https://finnhub.io/api/v1/stock/recommendation?symbol=#{symbol}&token=#{api_key}")
        res  = Net::HTTP.get_response(url)
        data = JSON.parse(res.body)
        next nil unless data.is_a?(Array) && !data.empty?

        latest = data.first
        {
          strong_buy:  latest['strongBuy'].to_i,
          buy:         latest['buy'].to_i,
          hold:        latest['hold'].to_i,
          sell:        latest['sell'].to_i,
          strong_sell: latest['strongSell'].to_i,
          period:      latest['period']
        }
      end

      if result
        store_cache(key, result)
        result
      else
        @persistent_cache[key]
      end
    rescue StandardError => e
      warn "[MarketDataService] Finnhub analyst fetch failed for #{symbol}: #{e.message}" unless test_env?
      @persistent_cache[key]
    end

    def fetch_company_profile(symbol)
      key = "profile:#{symbol}"
      cached = read_live_cache(key)
      return cached if cached

      # Use hardcoded profile for known ETFs
      if ETF_PROFILES.key?(symbol)
        profile = ETF_PROFILES[symbol].dup
        store_cache(key, profile)
        return profile
      end

      api_key = ENV['FINNHUB_API_KEY']
      unless api_key
        return @persistent_cache[key]
      end

      result = HealthRegistry.measure('finnhub_profile', reason_on_nil: 'empty_response') do
        url  = URI("https://finnhub.io/api/v1/stock/profile2?symbol=#{symbol}&token=#{api_key}")
        res  = Net::HTTP.get_response(url)
        data = JSON.parse(res.body)
        next nil unless data && !data.empty?

        {
          name:          data['name'],
          description:   data['description'] || "#{data['name']} (#{symbol})",
          exchange:      data['exchange'],
          industry:      data['finnhubIndustry'],
          market_cap:    data['marketCapitalization'],
          market_cap_currency: data['currency'],
          ipo:           data['ipo'],
          logo:          data['logo'],
          weburl:        data['weburl'],
          finnhub_type:  data['type'],
          ticker:        symbol,
          source: 'Finnhub'
        }
      end

      if result
        store_cache(key, result)
        result
      else
        @persistent_cache[key]
      end
    rescue StandardError => e
      warn "[MarketDataService] Finnhub profile fetch failed for #{symbol}: #{e.message}" unless test_env?
      @persistent_cache[key]
    end

    def fetch_historical(symbol, period = '1y')
      key = "candle:#{symbol}:#{period}"
      cached = read_live_cache(key)
      return cached if cached

      # Bootstrap all periods from a single prefetch pass (Yahoo-first),
      # then serve the requested period from that warmed cache.
      prefetched = prefetch_all_historical(symbol)
      if prefetched && prefetched[period] && !prefetched[period].empty?
        return prefetched[period]
      end

      range_cfg = YAHOO_RANGE_MAP[period] || YAHOO_RANGE_MAP['1y']
      # Provider waterfall, ordered by reliability for the typical free-tier
      # setup. Polygon sits high because it works universally for US tickers
      # (FMP free 402s on many less-covered symbols, Yahoo throttles by IP).
      result = HealthRegistry.measure('yahoo_chart',     reason_on_nil: 'empty_or_rate_limited') { fetch_historical_from_yahoo(symbol, range_cfg) } ||
               HealthRegistry.measure('fmp_history',     reason_on_nil: 'empty_or_rate_limited') { fetch_historical_from_fmp(symbol, period) } ||
               HealthRegistry.measure('polygon_history', reason_on_nil: 'empty_or_rate_limited') { fetch_historical_from_polygon(symbol, period) } ||
               HealthRegistry.measure('finnhub_candle',  reason_on_nil: 'empty_or_rate_limited') { fetch_historical_from_finnhub(symbol, period) } ||
               HealthRegistry.measure('tiingo_history',  reason_on_nil: 'empty_or_rate_limited') { fetch_historical_from_tiingo(symbol, period) } ||
               HealthRegistry.measure('alpha_vantage_weekly', reason_on_nil: 'empty_or_rate_limited') { fetch_historical_from_alpha_vantage(symbol, period) }

      if result
        store_cache(key, result)
        return result
      end

      # Stale fallback
      if @persistent_cache[key]
        warn "[MarketDataService] Historical fetch failed for #{symbol}:#{period} — serving stale cache" unless test_env?
        return @persistent_cache[key]
      end

      nil
    end

    def fetch_historical_from_tiingo(symbol, period)
      if @tiingo_hist_rate_limited_until && Time.now < @tiingo_hist_rate_limited_until
        return nil
      end

      api_key = ENV['TIINGO_API_KEY']
      return nil unless api_key
      return nil unless ProviderBudget.allow?(:tiingo)

      today  = Date.today
      start_date = case period
                   when '1d'  then today - 5      # go back a few days; slice to last 1-2 points
                   when '1m'  then today - 31
                   when '3m'  then today - 92
                   when 'ytd' then Date.new(today.year, 1, 1)
                   when '1y'  then today - 366
                   when '5y'  then today - (5 * 366)
                   else            today - 366
                   end

      url = URI("https://api.tiingo.com/tiingo/daily/#{symbol}/prices" \
                "?startDate=#{start_date}&resampleFreq=daily&token=#{api_key}")
      req = Net::HTTP::Get.new(url)
      req['Content-Type'] = 'application/json'

      res = Net::HTTP.start(url.host, url.port, use_ssl: true, read_timeout: 10, open_timeout: 5) { |http| http.request(req) }

      unless res.is_a?(Net::HTTPSuccess)
        if res.code == '429'
          @tiingo_hist_rate_limited_until = Time.now + 900
          warn "[MarketDataService] Tiingo historical rate limited for #{symbol}" unless test_env?
        else
          warn "[MarketDataService] Tiingo returned HTTP #{res.code} for #{symbol}" unless test_env?
        end
        return nil
      end

      data = JSON.parse(res.body)
      return nil unless data.is_a?(Array) && !data.empty?

      points = data.filter_map do |row|
        date  = row['date']&.slice(0, 10)
        close = row['close'] || row['adjClose']
        next unless date && close
        {
          date:      date,
          open:      (row['open']   || row['adjOpen'])&.to_f&.round(2),
          high:      (row['high']   || row['adjHigh'])&.to_f&.round(2),
          low:       (row['low']    || row['adjLow'])&.to_f&.round(2),
          close:     close.to_f.round(2),
          adj_close: row['adjClose']&.to_f&.round(4),
          volume:    (row['volume'] || row['adjVolume'])&.to_i
        }
      end.sort_by { |p| p[:date] }

      points.empty? ? nil : points
    rescue StandardError => e
      warn "[MarketDataService] Tiingo historical fetch failed for #{symbol}: #{e.message}" unless test_env?
      nil
    end

    def fetch_yahoo_crumb_and_cookie
      # Cache the crumb/cookie for 1 hour
      return [@yahoo_crumb, @yahoo_cookie] if @yahoo_crumb && @yahoo_crumb_fetched_at && (Time.now - @yahoo_crumb_fetched_at) < 3600

      # Step 1: hit Yahoo Finance to establish a session and collect cookies
      consent_url = URI('https://finance.yahoo.com/')
      consent_req = Net::HTTP::Get.new(consent_url)
      consent_req['User-Agent'] = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36'
      consent_res = Net::HTTP.start(consent_url.host, consent_url.port, use_ssl: true, read_timeout: 10, open_timeout: 5) { |h| h.request(consent_req) }
      raw_cookies = Array(consent_res.get_fields('set-cookie') || [])
      cookie_str  = raw_cookies.map { |c| c.split(';').first }.join('; ')

      # Step 2: fetch the crumb using the session cookie
      crumb_url = URI('https://query1.finance.yahoo.com/v1/test/getcrumb')
      crumb_req = Net::HTTP::Get.new(crumb_url)
      crumb_req['User-Agent'] = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36'
      crumb_req['Cookie']     = cookie_str
      crumb_res = Net::HTTP.start(crumb_url.host, crumb_url.port, use_ssl: true, read_timeout: 10, open_timeout: 5) { |h| h.request(crumb_req) }
      crumb = crumb_res.body.strip

      return [nil, nil] if crumb.empty? || crumb.include?('<')

      @yahoo_crumb           = crumb
      @yahoo_cookie          = cookie_str
      @yahoo_crumb_fetched_at = Time.now
      [crumb, cookie_str]
    rescue StandardError => e
      warn "[MarketDataService] Yahoo crumb fetch failed: #{e.message}" unless test_env?
      [nil, nil]
    end

    def fetch_historical_from_yahoo(symbol, range_cfg)
      if @yahoo_rate_limited_until && Time.now < @yahoo_rate_limited_until
        return nil
      end

      hosts = %w[query1.finance.yahoo.com query2.finance.yahoo.com]

      # First attempt: no crumb (works when Yahoo isn't requesting auth, saves 2 extra requests)
      hosts.each do |host|
        result = _yahoo_chart_request(symbol, host, range_cfg, crumb: nil, cookie: nil)
        return result if result
      end

      # Second attempt: crumb + cookie auth
      crumb, cookie = fetch_yahoo_crumb_and_cookie
      return nil unless crumb

      hosts.each do |host|
        result = _yahoo_chart_request(symbol, host, range_cfg, crumb: crumb, cookie: cookie)
        return result if result
      end

      nil
    end

    def _yahoo_chart_request(symbol, host, range_cfg, crumb:, cookie:)
      path = "/v8/finance/chart/#{symbol}?range=#{range_cfg[:range]}&interval=#{range_cfg[:interval]}&includePrePost=false"
      path += "&crumb=#{URI.encode_uri_component(crumb)}" if crumb
      url  = URI("https://#{host}#{path}")
      req  = Net::HTTP::Get.new(url)
      req['User-Agent']      = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36'
      req['Accept']          = 'application/json, text/plain, */*'
      req['Accept-Language'] = 'en-US,en;q=0.9'
      req['Referer']         = 'https://finance.yahoo.com/'
      req['Cookie']          = cookie if cookie

      res = Net::HTTP.start(url.host, url.port, use_ssl: true, read_timeout: 10, open_timeout: 5) { |http| http.request(req) }

      unless res.is_a?(Net::HTTPSuccess)
        if res.code == '429'
          @yahoo_rate_limited_until = Time.now + 300
          @yahoo_crumb = nil
          @yahoo_cookie = nil
        end
        return nil
      end

      parsed = JSON.parse(res.body)
      result = parsed.dig('chart', 'result', 0)
      return nil unless result

      timestamps = result['timestamp'] || []
      closes     = result.dig('indicators', 'quote', 0, 'close') || []
      adjcloses  = result.dig('indicators', 'adjclose', 0, 'adjclose') || []

      opens   = result.dig('indicators', 'quote', 0, 'open')   || []
      highs   = result.dig('indicators', 'quote', 0, 'high')   || []
      lows    = result.dig('indicators', 'quote', 0, 'low')    || []
      volumes = result.dig('indicators', 'quote', 0, 'volume') || []

      points = timestamps.each_with_index.filter_map do |ts, idx|
        close = closes[idx] || adjcloses[idx]
        next unless ts && close
        {
          date:      Time.at(ts).utc.strftime('%Y-%m-%d'),
          open:      opens[idx]&.to_f&.round(2),
          high:      highs[idx]&.to_f&.round(2),
          low:       lows[idx]&.to_f&.round(2),
          close:     close.to_f.round(2),
          adj_close: adjcloses[idx]&.to_f&.round(4),
          volume:    volumes[idx]&.to_i
        }
      end

      points.empty? ? nil : points
    rescue StandardError => e
      warn "[MarketDataService] Yahoo historical (#{host}) failed for #{symbol}: #{e.message}" unless test_env?
      nil
    end

    def fetch_historical_from_finnhub(symbol, period)
      api_key = ENV['FINNHUB_API_KEY']
      return nil unless api_key

      now = Time.now.to_i
      from = case period
             when '1d'  then (Time.now - (2 * 86_400)).to_i
             when '1m'  then (Time.now - (31 * 86_400)).to_i
             when '3m'  then (Time.now - (92 * 86_400)).to_i
             when 'ytd' then Time.new(Time.now.year, 1, 1).to_i
             when '1y'  then (Time.now - (366 * 86_400)).to_i
             when '5y'  then (Time.now - ((5 * 366) * 86_400)).to_i
             else            (Time.now - (366 * 86_400)).to_i
             end

      url = URI("https://finnhub.io/api/v1/stock/candle?symbol=#{symbol}&resolution=D&from=#{from}&to=#{now}&token=#{api_key}")
      res = Net::HTTP.get_response(url)
      return nil unless res.is_a?(Net::HTTPSuccess)

      data = JSON.parse(res.body)
      return nil unless data['s'] == 'ok'

      closes  = data['c'] || []
      opens   = data['o'] || []
      highs   = data['h'] || []
      lows    = data['l'] || []
      volumes = data['v'] || []
      times   = data['t'] || []
      points = times.each_with_index.filter_map do |ts, idx|
        close = closes[idx]
        next unless ts && close
        {
          date:   Time.at(ts).utc.strftime('%Y-%m-%d'),
          open:   opens[idx]&.to_f&.round(2),
          high:   highs[idx]&.to_f&.round(2),
          low:    lows[idx]&.to_f&.round(2),
          close:  close.to_f.round(2),
          volume: volumes[idx]&.to_i
        }
      end

      points.empty? ? nil : points
    rescue StandardError => e
      warn "[MarketDataService] Finnhub historical fetch failed for #{symbol}: #{e.message}" unless test_env?
      nil
    end

    # Polygon.io free tier — daily aggregates for the underlying. Adjusted
    # OHLCV (`adjusted: true` flag in PolygonService) so close ≈ adj_close;
    # we populate both. Free tier provides up to 2 years of history. For 5y
    # we return whatever is available — usually the trailing 24 months.
    def fetch_historical_from_polygon(symbol, period)
      today = Date.today
      from = case period
             when '1d'  then (today - 7).to_s
             when '1m'  then (today - 31).to_s
             when '3m'  then (today - 92).to_s
             when 'ytd' then Date.new(today.year, 1, 1).to_s
             when '1y'  then (today - 366).to_s
             when '5y'  then (today - 366 * 2).to_s # free tier caps at ~2y
             else            (today - 366).to_s
             end

      raw = Providers::PolygonService.daily_aggregates(symbol, from: from, to: today.to_s)
      return nil if raw.nil? || raw.empty?

      raw.map do |bar|
        close = bar['close'].to_f
        {
          date:      bar['date'],
          open:      bar['open']&.to_f&.round(2),
          high:      bar['high']&.to_f&.round(2),
          low:       bar['low']&.to_f&.round(2),
          close:     close.round(2),
          adj_close: close.round(4), # Polygon returns adjusted closes by default
          volume:    bar['volume']&.to_i
        }
      end
    rescue StandardError => e
      warn "[MarketDataService] Polygon historical fetch failed for #{symbol}: #{e.message}" unless test_env?
      nil
    end

    # FMP free-tier historical. Returns [{date:, open:, high:, low:, close:, volume:}]
    # sorted oldest→newest for the requested period window, or nil on failure.
    # Uses /historical-price-eod/full for OHLCV.
    def fetch_historical_from_fmp(symbol, period)
      all_points = fetch_fmp_historical_full(symbol)
      return nil if all_points.nil? || all_points.empty?

      today = Date.today
      cutoff = case period
               when '1d'  then today - 1
               when '1m'  then today - 30
               when '3m'  then today - 90
               when 'ytd' then Date.new(today.year, 1, 1)
               when '1y'  then today - 365
               when '5y'  then today - (5 * 365)
               else            today - 365
               end

      points = all_points.select { |p| Date.parse(p[:date]) >= cutoff }
      points.empty? ? nil : points
    rescue StandardError => e
      warn "[MarketDataService] FMP historical fetch failed for #{symbol}: #{e.message}" unless test_env?
      nil
    end

    # Shared FMP fetch: returns the full 5y series as [{date:, close:}] sorted
    # oldest→newest. Callers slice by period. Returns nil on any error.
    def fetch_fmp_historical_full(symbol)
      api_key = ENV['FMP_API_KEY']
      return nil unless api_key && !api_key.empty?

      url = URI("https://financialmodelingprep.com/stable/historical-price-eod/full" \
                "?symbol=#{symbol}&apikey=#{api_key}")
      res = Net::HTTP.get_response(url)
      unless res.is_a?(Net::HTTPSuccess)
        warn "[MarketDataService] FMP historical returned HTTP #{res.code} for #{symbol}" unless test_env?
        return nil
      end

      data = JSON.parse(res.body)
      return nil unless data.is_a?(Array) && !data.empty?

      data.filter_map do |row|
        date  = row['date']
        close = row['close'] || row['price']
        next unless date && close
        {
          date:      date.slice(0, 10),
          open:      row['open']&.to_f&.round(2),
          high:      row['high']&.to_f&.round(2),
          low:       row['low']&.to_f&.round(2),
          close:     close.to_f.round(2),
          adj_close: row['adjClose']&.to_f&.round(4),
          volume:    row['volume']&.to_i
        }
      end.sort_by { |p| p[:date] }
    rescue StandardError => e
      warn "[MarketDataService] FMP historical fetch failed for #{symbol}: #{e.message}" unless test_env?
      nil
    end

    def fetch_historical_from_alpha_vantage(symbol, period)
      api_key = ENV['ALPHA_VANTAGE_API_KEY']
      return nil unless api_key
      return nil unless ProviderBudget.allow?(:alpha_vantage)

      # Use weekly series — one API call covers all periods 1m through 5y
      url  = URI("https://www.alphavantage.co/query?function=TIME_SERIES_WEEKLY&symbol=#{symbol}&apikey=#{api_key}")
      res  = Net::HTTP.get_response(url)
      data = JSON.parse(res.body)

      series = data['Weekly Time Series']
      return nil unless series && !series.empty?

      # series is a Hash { "YYYY-MM-DD" => { "4. close" => "...", ... } }, newest first
      all_points = series.map do |date, vals|
        {
          date:   date,
          open:   vals['1. open']&.to_f&.round(2),
          high:   vals['2. high']&.to_f&.round(2),
          low:    vals['3. low']&.to_f&.round(2),
          close:  vals['4. close'].to_f.round(2),
          volume: vals['5. volume']&.to_i
        }
      end.sort_by { |p| p[:date] }

      # Slice by period
      cutoff = case period
               when '1d'  then Date.today - 1
               when '1m'  then Date.today - 30
               when '3m'  then Date.today - 90
               when 'ytd' then Date.new(Date.today.year, 1, 1)
               when '1y'  then Date.today - 365
               when '5y'  then Date.today - (5 * 365)
               else             Date.today - 365
               end

      points = all_points.select { |p| Date.parse(p[:date]) >= cutoff }
      points.empty? ? nil : points
    rescue StandardError => e
      warn "[MarketDataService] Alpha Vantage historical fetch failed for #{symbol}: #{e.message}" unless test_env?
      nil
    end

    # ---- Disk persistence (SQLite) ----
    #
    # The cache persists to a single SQLite database (CACHE_DB) — one row per
    # key, written with a single-row UPSERT on every store_cache. See
    # app/cache_db.rb for why this replaced market_cache.json.
    #
    # Persistence is disabled in the test env unless MARKET_CACHE_DB points
    # at a (temp) database, so specs can never touch the dev's real cache.

    public

    def cache_db_path
      ENV['MARKET_CACHE_DB'].to_s.empty? ? CACHE_DB : ENV['MARKET_CACHE_DB']
    end

    def persistence_enabled?
      !test_env? || !ENV['MARKET_CACHE_DB'].to_s.empty?
    end

    # Memoised per path so specs that swap MARKET_CACHE_DB get a fresh handle.
    def cache_db
      return nil unless persistence_enabled?
      path = cache_db_path
      if @cache_db.nil? || @cache_db.path != path
        @cache_db&.close
        @cache_db = CacheDB.new(path)
      end
      @cache_db
    end

    private

    def persist_entry(key, value, ts)
      db = cache_db
      return unless db
      type, symbol, period = _parse_cache_key(key)
      db.put(key, type: type, symbol: symbol, period: period,
                  value: serialize_value(value), cached_at: ts)
    rescue StandardError => e
      warn "[MarketDataService] Failed to persist cache entry #{key}: #{e.message}"
    end

    def delete_persisted(keys)
      cache_db&.delete(keys)
    rescue StandardError => e
      warn "[MarketDataService] Failed to delete cache entries #{keys.inspect}: #{e.message}"
    end

    # Serializes a value for JSON storage (symbol keys → string keys).
    def serialize_value(value)
      case value
      when Array
        value.map { |item| item.is_a?(Hash) ? item.transform_keys(&:to_s) : item }
      when Hash
        value.transform_keys(&:to_s)
      else
        value
      end
    end

    public

    # Merges rows written by OTHER processes (Sidekiq) into the in-memory
    # caches. Returns the number of entries applied. A row is skipped when
    # this process already holds an equal-or-newer copy, so our own writes
    # are never rolled back. Deletions made elsewhere are not propagated.
    def sync_from_db!
      db = cache_db
      return 0 unless db

      CACHE_LOCK.synchronize do
        since = (@sync_high_water || Time.at(0)) - 1 # 1s overlap; applying twice is harmless
        applied = 0
        newest = @sync_high_water
        db.changed_since(since).each do |key, raw, ts|
          next if ts.nil?
          newest = ts if newest.nil? || ts > newest
          local = @cache_timestamps[key]
          next if local && local >= ts
          value = deserialize_value(key, raw)
          @persistent_cache[key] = value
          @cache[key]            = value
          @cache_timestamps[key] = ts
          applied += 1
        end
        @sync_high_water = newest
        applied
      end
    rescue StandardError => e
      warn "[MarketDataService] sync_from_db! failed: #{e.message}"
      0
    end

    # sync_from_db! at most once per SYNC_INTERVAL; cheap enough to call from
    # a request `before` filter.
    def sync_from_db_if_due!(now: Time.now)
      return 0 unless cache_db
      due = CACHE_LOCK.synchronize do
        next false if @last_sync_at && now - @last_sync_at < SYNC_INTERVAL
        @last_sync_at = now
        true
      end
      due ? sync_from_db! : 0
    end

    private

    # Loads every persisted entry into BOTH @persistent_cache and @cache.
    # Seeding the live cache matters: cache_entry_fresh? still gates by
    # timestamp, so stale entries get discarded on first read, but fresh ones
    # avoid a provider round-trip on every /portfolio view post-restart.
    #
    # On first run against an empty database, imports the legacy JSON caches
    # (market_cache.json + the per-symbol mirror) so no warm data is lost.
    def load_from_disk
      db = cache_db
      return unless db

      migrate_legacy_json!(db) if db.count.zero?

      CACHE_LOCK.synchronize do
        @sync_high_water = Time.now
        db.each_entry do |key, raw, ts|
          value = deserialize_value(key, raw)
          @persistent_cache[key] = value
          @cache[key]            = value
          @cache_timestamps[key] = ts
        end
      end
    rescue StandardError => e
      warn "[MarketDataService] Failed to load cache from #{cache_db_path}: #{e.message}"
    end

    # One-time import of the pre-SQLite JSON caches on first boot against an
    # empty database. Same code path (and duplicate rules) as `make import-cache`
    # — see app/cache_importer.rb. Legacy files are left in place.
    def migrate_legacy_json!(db)
      result = CacheImporter.run(db: db)
      return if result.written.zero?
      puts "[MarketDataService] Imported #{result.written} legacy JSON cache entries into #{db.path}" unless test_env?
    rescue StandardError => e
      warn "[MarketDataService] Legacy cache import failed: #{e.message}"
    end
    
    def deserialize_value(key, value)
      if key.start_with?('analyst:', 'profile:')
        value.is_a?(Hash) ? value.transform_keys(&:to_sym) : value
      elsif key.start_with?('candle:')
        value.is_a?(Array) ? value.map { |h| h.is_a?(Hash) ? h.transform_keys(&:to_sym) : h } : value
      else
        value  # quote data keeps string keys as-is
      end
    end

    # Parses a cache key into [type, symbol, period]
    def _parse_cache_key(key)
      if key.start_with?('analyst:')
        ['analyst', key.sub('analyst:', ''), nil]
      elsif key.start_with?('profile:')
        ['profile', key.sub('profile:', ''), nil]
      elsif key.start_with?('candle:')
        parts = key.split(':')  # ["candle", "SYMBOL", "PERIOD"]
        ['candle', parts[1], parts[2]]
      else
        ['quote', key, nil]
      end
    end

    # Load the persisted cache immediately at class load so data survives
    # restarts. Must be defined AFTER load_from_disk so it can call it.
    def _boot_load
      return unless persistence_enabled?
      load_from_disk
      puts "[MarketDataService] Cache loaded from #{cache_db_path} (#{@persistent_cache.size} entries)" unless test_env?
    rescue StandardError => e
      warn "[MarketDataService] Failed to load cache at #{cache_db_path}: #{e.message}"
    end
  end

  _boot_load
end
