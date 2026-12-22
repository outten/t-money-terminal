require 'sqlite3'
require 'json'
require 'time'
require 'fileutils'

# CacheDB — SQLite-backed persistence for MarketDataService's key/value cache.
#
# Replaces the old monolithic data/cache/market_cache.json (rewritten in full,
# non-atomically, on every store_cache) and the per-symbol JSON mirror under
# data/cache/{quotes,historical,analyst,profiles}/.
#
# One row per cache key. Each write is a single-row UPSERT inside SQLite's own
# transaction, so:
#   - a write costs O(entry), not O(whole cache)
#   - a crash mid-write can't leave a torn file
#   - the web server, scheduler and refresh scripts (separate processes) can
#     write concurrently — WAL mode + busy_timeout serialise them safely.
#
# Values are stored as JSON text with string keys; MarketDataService owns
# (de)serialisation so the in-memory shapes (symbol keys for analyst/profile/
# candle, string keys for quotes) stay exactly as before.
class CacheDB
  BUSY_TIMEOUT_MS = 5000

  SCHEMA = <<~SQL.freeze
    CREATE TABLE IF NOT EXISTS cache_entries (
      key       TEXT PRIMARY KEY,
      type      TEXT NOT NULL,
      symbol    TEXT,
      period    TEXT,
      value     TEXT NOT NULL,
      cached_at TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_cache_entries_symbol ON cache_entries(symbol);
    CREATE INDEX IF NOT EXISTS idx_cache_entries_cached_at ON cache_entries(julianday(cached_at));
  SQL

  attr_reader :path

  def initialize(path)
    @path  = path
    @mutex = Mutex.new
    @db    = nil
    @pid   = nil
  end

  # Insert or replace one entry. `cached_at` is a Time (or nil).
  def put(key, type:, symbol:, period:, value:, cached_at:)
    with_db do |db|
      db.execute(<<~SQL, [key, type, symbol, period, JSON.generate(value), cached_at&.iso8601(3)])
        INSERT INTO cache_entries (key, type, symbol, period, value, cached_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET
          type = excluded.type, symbol = excluded.symbol, period = excluded.period,
          value = excluded.value, cached_at = excluded.cached_at
      SQL
    end
  end

  # Bulk insert inside one transaction (used by the legacy JSON migration).
  # rows: array of hashes with the same keys `put` takes.
  def put_many(rows)
    return 0 if rows.empty?
    with_db do |db|
      db.transaction do
        stmt = db.prepare(<<~SQL)
          INSERT INTO cache_entries (key, type, symbol, period, value, cached_at)
          VALUES (?, ?, ?, ?, ?, ?)
          ON CONFLICT(key) DO UPDATE SET
            type = excluded.type, symbol = excluded.symbol, period = excluded.period,
            value = excluded.value, cached_at = excluded.cached_at
        SQL
        begin
          rows.each do |r|
            stmt.execute(r[:key], r[:type], r[:symbol], r[:period],
                         JSON.generate(r[:value]), r[:cached_at]&.iso8601(3))
          end
        ensure
          stmt.close
        end
      end
    end
    rows.size
  end

  def delete(keys)
    keys = Array(keys)
    return if keys.empty?
    with_db do |db|
      db.transaction do
        keys.each { |k| db.execute('DELETE FROM cache_entries WHERE key = ?', [k]) }
      end
    end
  end

  # Yields [key, parsed_value, cached_at_time_or_nil] for every row.
  def each_entry
    with_db do |db|
      db.execute('SELECT key, value, cached_at FROM cache_entries') do |key, value, cached_at|
        parsed = begin
          JSON.parse(value)
        rescue JSON::ParserError
          next
        end
        ts = cached_at ? (Time.parse(cached_at) rescue nil) : nil
        yield key, parsed, ts
      end
    end
  end

  # { key => [value_json_text, cached_at_time_or_nil] } for every row. Used by
  # CacheImporter to skip candidates that are identical to, or older than,
  # what's already stored.
  def index
    out = {}
    with_db do |db|
      db.execute('SELECT key, value, cached_at FROM cache_entries') do |key, value, cached_at|
        out[key] = [value, cached_at ? (Time.parse(cached_at) rescue nil) : nil]
      end
    end
    out
  end

  # Rows written after `time`, as [[key, parsed_value, cached_at], ...] oldest
  # first. Compares by instant (julianday), so mixed UTC offsets in stored
  # timestamps can't misorder it. Lets the web process pick up rows that the
  # Sidekiq process wrote.
  def changed_since(time)
    out = []
    with_db do |db|
      db.execute(<<~SQL, [time.utc.iso8601(3)]) do |key, value, cached_at|
        SELECT key, value, cached_at FROM cache_entries
        WHERE julianday(cached_at) > julianday(?)
        ORDER BY julianday(cached_at)
      SQL
        parsed = begin
          JSON.parse(value)
        rescue JSON::ParserError
          next
        end
        out << [key, parsed, (Time.parse(cached_at) rescue nil)]
      end
    end
    out
  end

  def count
    with_db { |db| db.get_first_value('SELECT COUNT(*) FROM cache_entries').to_i }
  end

  # Counts per type, e.g. { 'quote' => 541, 'candle' => 3150, ... }
  def counts_by_type
    with_db do |db|
      db.execute('SELECT type, COUNT(*) FROM cache_entries GROUP BY type').to_h
    end
  end

  def clear!
    with_db { |db| db.execute('DELETE FROM cache_entries') }
  end

  # Size of the database including its WAL sidecar, in bytes.
  def size_bytes
    [path, "#{path}-wal"].sum { |p| File.exist?(p) ? File.size(p) : 0 }
  end

  def close
    @mutex.synchronize do
      @db&.close
      @db  = nil
      @pid = nil
    end
  rescue StandardError
    nil
  end

  private

  # One connection per process, serialised across threads (request threads +
  # HistoricalPrefetcher). Reopened after fork, since SQLite connections must
  # not cross a fork boundary.
  def with_db
    @mutex.synchronize do
      if @db.nil? || @pid != Process.pid
        @db  = open_db
        @pid = Process.pid
      end
      yield @db
    end
  end

  def open_db
    FileUtils.mkdir_p(File.dirname(path))
    db = SQLite3::Database.new(path)
    db.busy_timeout = BUSY_TIMEOUT_MS
    db.execute('PRAGMA journal_mode = WAL')
    db.execute('PRAGMA synchronous = NORMAL')
    db.execute_batch(SCHEMA)
    db
  end
end
