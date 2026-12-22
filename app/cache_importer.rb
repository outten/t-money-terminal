require 'json'
require 'time'

# CacheImporter — loads JSON market-data caches into the SQLite cache (CacheDB).
#
# Sources, read from `source_dir` (default: data/cache):
#   market_cache.json                     monolithic cache: { "cache" => {key => value}, "timestamps" => {key => iso8601} }
#   quotes/<SYM>.json                     per-symbol files: { "data" => value, "cached_at" => iso8601 }
#   historical/<SYM>_<PERIOD>.json
#   analyst/<SYM>.json
#   profiles/<SYM>.json
#
# Duplicate handling. Each cache key ends up in the database at most once:
#   1. Across sources: when several files carry the same key, the copy with
#      the newest timestamp wins (on a tie, market_cache.json wins).
#   2. Against the database: a candidate is skipped if the stored value is
#      identical, or if the stored row is at least as new. Only new keys and
#      strictly newer copies are written.
#   3. Writes are UPSERTs on the primary key, in one transaction, so re-running
#      the import is idempotent: the second run writes nothing.
#
# Used by `make import-cache` (scripts/import_cache.rb) and automatically by
# MarketDataService on first boot against an empty database.
module CacheImporter
  Result = Struct.new(
    :files_scanned,      # JSON files read
    :entries_found,      # entries seen across all sources, before de-duplication
    :source_duplicates,  # entries dropped because another source had a newer (or equal) copy
    :invalid,            # unreadable files / unrecognised names / wrong value shape
    :inserted,           # keys new to the database
    :updated,            # keys whose stored copy was older
    :unchanged,          # identical value already stored
    :stale,              # stored copy is the same age or newer, value differs
    keyword_init: true
  ) do
    def written = inserted + updated
  end

  module_function

  def run(db:, source_dir: nil, dry_run: false)
    source_dir ||= MarketDataService::CACHE_DIR
    result = Result.new(files_scanned: 0, entries_found: 0, source_duplicates: 0, invalid: 0,
                        inserted: 0, updated: 0, unchanged: 0, stale: 0)

    candidates = collect(source_dir, result)
    existing   = db.index
    rows       = []

    candidates.each do |key, row|
      stored_value, stored_ts = existing[key]
      if stored_value.nil?
        result.inserted += 1
      elsif (JSON.parse(stored_value) rescue nil) == row[:value]
        result.unchanged += 1
        next
      elsif stored_ts && (row[:cached_at].nil? || row[:cached_at] <= stored_ts)
        result.stale += 1
        next
      else
        result.updated += 1
      end
      rows << row
    end

    db.put_many(rows) unless dry_run || rows.empty?
    result
  end

  # Returns { key => row } with one row per key: the newest copy across sources.
  def collect(source_dir, result)
    candidates = {}

    monolithic_files(source_dir).each do |file|
      payload = read_json(file, result) or next
      stamps  = payload['timestamps'].is_a?(Hash) ? payload['timestamps'] : {}
      (payload['cache'].is_a?(Hash) ? payload['cache'] : {}).each do |key, value|
        offer(candidates, build_row(key, value, parse_time(stamps[key])), result)
      end
    end

    MarketDataService::LEGACY_HIERARCHICAL_DIRS.each do |subdir, type|
      Dir.glob(File.join(source_dir, subdir, '*.json')).sort.each do |file|
        key = key_for(type, File.basename(file, '.json'))
        unless key
          result.invalid += 1
          next
        end
        payload = read_json(file, result) or next
        unless payload.is_a?(Hash) && payload.key?('data')
          result.invalid += 1
          next
        end
        ts = parse_time(payload['cached_at']) || File.mtime(file)
        offer(candidates, build_row(key, payload['data'], ts), result)
      end
    end

    candidates
  end

  # Keep the newest copy of each key; count the losers as duplicates.
  def offer(candidates, row, result)
    result.entries_found += 1
    unless valid_shape?(row)
      result.invalid += 1
      return
    end

    current = candidates[row[:key]]
    if current.nil?
      candidates[row[:key]] = row
    else
      result.source_duplicates += 1
      candidates[row[:key]] = row if newer?(row[:cached_at], current[:cached_at])
    end
  end

  def newer?(a, b)
    return false if a.nil?
    b.nil? || a > b
  end

  # The monolithic file in source_dir; for the default dir also the older
  # .cache/ and tmp/ locations the app used before data/cache/.
  def monolithic_files(source_dir)
    files = [File.join(source_dir, 'market_cache.json')]
    if File.expand_path(source_dir) == File.expand_path(MarketDataService::CACHE_DIR)
      files += [MarketDataService::LEGACY_CACHE_FILE, MarketDataService::LEGACY_TMP_CACHE_FILE]
    end
    files.uniq.select { |f| File.file?(f) }
  end

  def build_row(key, value, ts)
    type, symbol, period = MarketDataService.send(:_parse_cache_key, key)
    { key: key, type: type, symbol: symbol, period: period, value: value, cached_at: ts }
  end

  # Candles are arrays of bars; everything else is a hash.
  def valid_shape?(row)
    row[:type] == 'candle' ? row[:value].is_a?(Array) : row[:value].is_a?(Hash)
  end

  # Rebuilds a cache key from a per-symbol filename.
  #   quotes/AAPL.json          → "AAPL"
  #   historical/BRK_B_1y.json  → "candle:BRK_B:1y"
  def key_for(type, basename)
    case type
    when 'quote'   then basename
    when 'analyst' then "analyst:#{basename}"
    when 'profile' then "profile:#{basename}"
    when 'candle'
      symbol, _, period = basename.rpartition('_')
      return nil if symbol.empty? || !MarketDataService::YAHOO_RANGE_MAP.key?(period)
      "candle:#{symbol}:#{period}"
    end
  end

  def read_json(file, result)
    result.files_scanned += 1
    JSON.parse(File.read(file))
  rescue StandardError
    result.invalid += 1
    nil
  end

  def parse_time(value)
    value ? Time.parse(value.to_s) : nil
  rescue ArgumentError
    nil
  end
end
