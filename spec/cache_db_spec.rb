ENV['RACK_ENV'] = 'test'
require 'rspec'
require 'tmpdir'
require 'json'
require_relative '../app/cache_db'
require_relative '../app/market_data_service'

RSpec.describe CacheDB do
  around(:each) do |ex|
    Dir.mktmpdir { |dir| @dir = dir; ex.run }
  end

  let(:db) { CacheDB.new(File.join(@dir, 'cache.sqlite3')) }
  after { db.close }

  def put(key, value, type: 'quote', ts: Time.now)
    db.put(key, type: type, symbol: key, period: nil, value: value, cached_at: ts)
  end

  def entries
    out = {}
    db.each_entry { |k, v, ts| out[k] = [v, ts] }
    out
  end

  it 'round-trips values and timestamps' do
    ts = Time.at(1_700_000_000.123)
    put('AAPL', { '05. price' => '150.0' }, ts: ts)
    value, read_ts = entries['AAPL']
    expect(value).to eq('05. price' => '150.0')
    expect(read_ts.to_f).to be_within(0.001).of(ts.to_f)
  end

  it 'upserts — a second put replaces the row instead of duplicating it' do
    put('AAPL', { 'p' => '1' })
    put('AAPL', { 'p' => '2' })
    expect(db.count).to eq(1)
    expect(entries['AAPL'].first).to eq('p' => '2')
  end

  it 'deletes specific keys and clears everything' do
    put('AAPL', { 'p' => '1' })
    put('MSFT', { 'p' => '2' })
    db.delete(['AAPL'])
    expect(entries.keys).to eq(['MSFT'])
    db.clear!
    expect(db.count).to eq(0)
  end

  it 'bulk-inserts in one transaction and reports counts by type' do
    rows = [
      { key: 'AAPL', type: 'quote', symbol: 'AAPL', period: nil, value: {}, cached_at: nil },
      { key: 'candle:AAPL:1y', type: 'candle', symbol: 'AAPL', period: '1y', value: [], cached_at: nil }
    ]
    expect(db.put_many(rows)).to eq(2)
    expect(db.counts_by_type).to eq('quote' => 1, 'candle' => 1)
  end

  it 'uses WAL journaling so separate processes can read while one writes' do
    put('AAPL', {})
    raw  = SQLite3::Database.new(db.path)
    mode = raw.get_first_value('PRAGMA journal_mode')
    raw.close
    expect(mode).to eq('wal')
  end

  it 'survives concurrent writers in separate processes (web server + scheduler)' do
    path = db.path
    put('seed', {}) # create schema before forking
    db.close

    pids = 2.times.map do |n|
      fork do
        child = CacheDB.new(path)
        100.times { |i| child.put("P#{n}_#{i}", type: 'quote', symbol: "P#{n}", period: nil, value: { 'i' => i }, cached_at: Time.now) }
        child.close
        exit!(0)
      end
    end
    statuses = pids.map { |pid| Process.wait2(pid).last }
    expect(statuses).to all(be_success)
    expect(CacheDB.new(path).count).to eq(201)
  end
end

RSpec.describe 'MarketDataService SQLite persistence' do
  around(:each) do |ex|
    saved = %i[@cache @persistent_cache @cache_timestamps].to_h { |iv| [iv, MarketDataService.instance_variable_get(iv)] }
    Dir.mktmpdir do |dir|
      @dir = dir
      ENV['MARKET_CACHE_DB'] = File.join(dir, 'market_cache.sqlite3')
      wipe_memory!
      ex.run
    ensure
      MarketDataService.cache_db&.close
      ENV.delete('MARKET_CACHE_DB')
      saved.each { |iv, v| MarketDataService.instance_variable_set(iv, v) }
    end
  end

  def wipe_memory!
    MarketDataService.instance_variable_set(:@cache, {})
    MarketDataService.instance_variable_set(:@persistent_cache, {})
    MarketDataService.instance_variable_set(:@cache_timestamps, {})
  end

  def restart!
    wipe_memory!
    MarketDataService.send(:load_from_disk)
  end

  let(:persistent) { MarketDataService.instance_variable_get(:@persistent_cache) }

  it 'persists exactly one row per store_cache (no whole-cache rewrite)' do
    db = MarketDataService.cache_db
    expect(db).to receive(:put).once.and_call_original
    expect(db).not_to receive(:put_many)
    MarketDataService.send(:store_cache, 'AAPL', { '05. price' => '150.0' })
    expect(db.count).to eq(1)
  end

  it 'restores every cache shape with the same key types after a restart' do
    bars = [{ date: '2026-12-01', close: 100.0 }]
    MarketDataService.send(:store_cache, 'AAPL', { '05. price' => '150.0' })
    MarketDataService.send(:store_cache, 'analyst:AAPL', { strong_buy: 3 })
    MarketDataService.send(:store_cache, 'profile:AAPL', { name: 'Apple' })
    MarketDataService.send(:store_cache, 'candle:AAPL:1y', bars)

    restart!

    expect(persistent['AAPL']).to eq('05. price' => '150.0')   # quotes keep string keys
    expect(persistent['analyst:AAPL']).to eq(strong_buy: 3)     # others get symbol keys back
    expect(persistent['profile:AAPL']).to eq(name: 'Apple')
    expect(persistent['candle:AAPL:1y']).to eq(bars)
    expect(MarketDataService.instance_variable_get(:@cache_timestamps)['AAPL']).to be_a(Time)
  end

  it 'bust_historical_for_symbol! removes the candle rows but keeps the quote' do
    MarketDataService.send(:store_cache, 'AAPL', { '05. price' => '150.0' })
    MarketDataService.send(:store_cache, 'candle:AAPL:1y', [{ date: '2026-12-01' }])
    MarketDataService.bust_historical_for_symbol!('AAPL')
    restart!
    expect(persistent.keys).to eq(['AAPL'])
  end

  it 'bust_cache_for_symbol! removes every row for that symbol only' do
    MarketDataService.send(:store_cache, 'AAPL', {})
    MarketDataService.send(:store_cache, 'analyst:AAPL', {})
    MarketDataService.send(:store_cache, 'MSFT', {})
    MarketDataService.bust_cache_for_symbol!('AAPL')
    restart!
    expect(persistent.keys).to eq(['MSFT'])
  end

  describe 'legacy JSON migration' do
    before do
      stub_const('MarketDataService::CACHE_DIR', @dir)
      stub_const('MarketDataService::CACHE_FILE', File.join(@dir, 'market_cache.json'))
      stub_const('MarketDataService::LEGACY_CACHE_FILE', File.join(@dir, 'none1.json'))
      stub_const('MarketDataService::LEGACY_TMP_CACHE_FILE', File.join(@dir, 'none2.json'))
    end

    def write_json(rel, payload)
      path = File.join(@dir, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, JSON.generate(payload))
    end

    it 'imports market_cache.json plus per-symbol files on first boot, monolithic file winning' do
      write_json('market_cache.json',
                 'cache'      => { 'AAPL' => { '05. price' => 'mono' } },
                 'timestamps' => { 'AAPL' => '2026-12-01T10:00:00-05:00' })
      write_json('quotes/AAPL.json',          'data' => { '05. price' => 'file' }, 'cached_at' => '2026-11-01T10:00:00-05:00')
      write_json('quotes/MSFT.json',          'data' => { '05. price' => '400' },  'cached_at' => '2026-12-02T10:00:00-05:00')
      write_json('historical/BRK_B_1y.json',  'data' => [{ 'date' => '2026-12-01' }], 'cached_at' => '2026-12-02T10:00:00-05:00')
      write_json('analyst/MSFT.json',         'data' => { 'buy' => 4 }, 'cached_at' => '2026-12-02T10:00:00-05:00')
      write_json('historical/garbage.json',   'data' => [])  # no _period suffix → skipped

      MarketDataService.send(:load_from_disk)

      expect(persistent['AAPL']).to eq('05. price' => 'mono')
      expect(persistent['MSFT']).to eq('05. price' => '400')
      expect(persistent['candle:BRK_B:1y']).to eq([{ date: '2026-12-01' }])
      expect(persistent['analyst:MSFT']).to eq(buy: 4)
      expect(persistent.keys).not_to include(a_string_including('garbage'))
      expect(MarketDataService.instance_variable_get(:@cache_timestamps)['AAPL'])
        .to eq(Time.parse('2026-12-01T10:00:00-05:00'))
      # Legacy files are left in place for the user to delete.
      expect(File.exist?(File.join(@dir, 'market_cache.json'))).to be true
    end

    it 'does not re-import once the database has rows' do
      MarketDataService.send(:store_cache, 'NVDA', { '05. price' => '1' })
      write_json('market_cache.json', 'cache' => { 'AAPL' => {} }, 'timestamps' => {})
      restart!
      expect(persistent.keys).to eq(['NVDA'])
    end
  end
end

RSpec.describe 'MarketDataService.clear_all_caches! in the test env' do
  it 'never touches the real on-disk cache when MARKET_CACHE_DB is unset' do
    Dir.mktmpdir do |dir|
      legacy = File.join(dir, 'market_cache.json')
      File.write(legacy, '{}')
      FileUtils.mkdir_p(File.join(dir, 'quotes'))
      stub_const('MarketDataService::CACHE_DIR', dir)
      stub_const('MarketDataService::CACHE_FILE', legacy)

      expect(MarketDataService.cache_db).to be_nil
      MarketDataService.clear_all_caches!

      expect(File.exist?(legacy)).to be true
      expect(Dir.exist?(File.join(dir, 'quotes'))).to be true
    end
  end
end

RSpec.describe CacheImporter do
  around(:each) do |ex|
    Dir.mktmpdir do |dir|
      @dir = dir
      @src = File.join(dir, 'src')
      FileUtils.mkdir_p(@src)
      ex.run
    end
  end

  let(:db) { CacheDB.new(File.join(@dir, 'cache.sqlite3')) }
  after { db.close }

  def write_json(rel, payload)
    path = File.join(@src, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate(payload))
  end

  def stored(key)
    db.index[key]&.then { |v, ts| [JSON.parse(v), ts] }
  end

  def import(**opts) = CacheImporter.run(db: db, source_dir: @src, **opts)

  it 'keeps one row per key — the newest copy across sources' do
    write_json('market_cache.json',
               'cache'      => { 'AAPL' => { 'p' => 'old-mono' }, 'MSFT' => { 'p' => 'new-mono' } },
               'timestamps' => { 'AAPL' => '2026-11-01T10:00:00Z', 'MSFT' => '2026-12-05T10:00:00Z' })
    write_json('quotes/AAPL.json', 'data' => { 'p' => 'new-file' }, 'cached_at' => '2026-12-01T10:00:00Z')
    write_json('quotes/MSFT.json', 'data' => { 'p' => 'old-file' }, 'cached_at' => '2026-12-01T10:00:00Z')

    r = import
    expect(r.entries_found).to eq(4)
    expect(r.source_duplicates).to eq(2)
    expect(r.inserted).to eq(2)
    expect(db.count).to eq(2)
    expect(stored('AAPL').first).to eq('p' => 'new-file')
    expect(stored('MSFT').first).to eq('p' => 'new-mono')
  end

  it 'is idempotent — a second run writes nothing' do
    write_json('quotes/AAPL.json', 'data' => { 'p' => '1' }, 'cached_at' => '2026-12-01T10:00:00Z')
    write_json('historical/AAPL_1y.json', 'data' => [{ 'date' => '2026-12-01' }], 'cached_at' => '2026-12-01T10:00:00Z')
    expect(import.written).to eq(2)

    expect(db).not_to receive(:put_many)
    second = import
    expect(second.written).to eq(0)
    expect(second.unchanged).to eq(2)
    expect(db.count).to eq(2)
  end

  it 'skips copies older than the stored row and updates from strictly newer ones' do
    db.put('AAPL', type: 'quote', symbol: 'AAPL', period: nil, value: { 'p' => 'db' }, cached_at: Time.parse('2026-12-10T10:00:00Z'))
    db.put('MSFT', type: 'quote', symbol: 'MSFT', period: nil, value: { 'p' => 'db' }, cached_at: Time.parse('2026-12-01T10:00:00Z'))
    write_json('quotes/AAPL.json', 'data' => { 'p' => 'older' }, 'cached_at' => '2026-12-05T10:00:00Z')
    write_json('quotes/MSFT.json', 'data' => { 'p' => 'newer' }, 'cached_at' => '2026-12-05T10:00:00Z')

    r = import
    expect(r.stale).to eq(1)
    expect(r.updated).to eq(1)
    expect(stored('AAPL').first).to eq('p' => 'db')
    expect(stored('MSFT').first).to eq('p' => 'newer')
  end

  it 'dry run reports without writing' do
    write_json('quotes/AAPL.json', 'data' => { 'p' => '1' }, 'cached_at' => '2026-12-01T10:00:00Z')
    r = import(dry_run: true)
    expect(r.inserted).to eq(1)
    expect(db.count).to eq(0)
  end

  it 'counts unreadable files, unknown names and wrong value shapes as invalid' do
    File.write(File.join(FileUtils.mkdir_p(File.join(@src, 'quotes')).first, 'BAD.json'), '{not json')
    write_json('historical/NOPERIOD.json', 'data' => [])
    write_json('historical/AAPL_1y.json', 'data' => { 'not' => 'an array' })
    write_json('quotes/GOOD.json', 'data' => { 'p' => '1' })

    r = import
    expect(r.invalid).to eq(3)
    expect(r.inserted).to eq(1)
    expect(db.index.keys).to eq(['GOOD'])
  end
end

RSpec.describe 'cross-process cache sync' do
  require 'tmpdir'
  let(:dir) { Dir.mktmpdir }
  let(:path) { File.join(dir, 'sync.sqlite3') }

  around do |ex|
    old = ENV['MARKET_CACHE_DB']
    ENV['MARKET_CACHE_DB'] = path
    MarketDataService.clear_all_caches!
    MarketDataService.instance_variable_set(:@cache_db, nil)
    ex.run
    ENV['MARKET_CACHE_DB'] = old
    ENV.delete('MARKET_CACHE_DB') if old.nil?
    MarketDataService.instance_variable_set(:@cache_db, nil)
    MarketDataService.clear_all_caches!
    FileUtils.rm_rf(dir)
  end

  def other_writer
    CacheDB.new(path)
  end

  it 'CacheDB#changed_since returns only newer rows' do
    db = other_writer
    t0 = Time.now
    db.put('OLD', type: 'quote', symbol: 'OLD', period: nil, value: { 'a' => 1 }, cached_at: t0 - 100)
    db.put('NEW', type: 'quote', symbol: 'NEW', period: nil, value: { 'a' => 2 }, cached_at: t0)
    expect(db.changed_since(t0 - 10).map(&:first)).to eq(['NEW'])
  end

  it 'sync_from_db! merges a row written by another handle' do
    MarketDataService.send(:load_from_disk)
    other_writer.put('ZZZ', type: 'quote', symbol: 'ZZZ', period: nil,
                     value: { '05. price' => '9.99' }, cached_at: Time.now + 1)
    expect(MarketDataService.sync_from_db!).to eq(1)
    expect(MarketDataService.quote_cached('ZZZ')).to include('05. price' => '9.99')
  end

  it 'does not roll back a newer local entry' do
    MarketDataService.send(:load_from_disk)
    other_writer.put('ZZZ', type: 'quote', symbol: 'ZZZ', period: nil,
                     value: { '05. price' => '1.00' }, cached_at: Time.now - 50)
    MarketDataService.send(:store_cache, 'ZZZ', { '05. price' => '2.00' })
    MarketDataService.sync_from_db!
    expect(MarketDataService.quote_cached('ZZZ')).to include('05. price' => '2.00')
  end

  it 'sync_from_db_if_due! runs at most once per interval' do
    MarketDataService.send(:load_from_disk)
    t = Time.now
    expect(MarketDataService).to receive(:sync_from_db!).once.and_return(0)
    MarketDataService.sync_from_db_if_due!(now: t)
    MarketDataService.sync_from_db_if_due!(now: t + 5)
  end
end

RSpec.describe ImportSnapshotStore, 'memoization' do
  require 'tmpdir'
  around do |ex|
    Dir.mktmpdir do |dir|
      old = ENV['IMPORT_SNAPSHOT_DIR']
      ENV['IMPORT_SNAPSHOT_DIR'] = dir
      ImportSnapshotStore.clear_memo!
      ex.run
      ENV['IMPORT_SNAPSHOT_DIR'] = old
      ENV.delete('IMPORT_SNAPSHOT_DIR') if old.nil?
      ImportSnapshotStore.clear_memo!
    end
  end

  it 'parses each file once until it changes' do
    ImportSnapshotStore.write(source: 'fidelity', basename: 'Portfolio_Positions_Apr-29-2026', data: { 'positions' => [] })
    expect(JSON).to receive(:parse).once.and_call_original
    5.times { ImportSnapshotStore.latest(source: 'fidelity') }
  end

  it 'picks up a rewritten file and returns frozen data' do
    ImportSnapshotStore.write(source: 'fidelity', basename: 'Portfolio_Positions_Apr-29-2026', data: { 'positions' => [] })
    a = ImportSnapshotStore.latest(source: 'fidelity')
    expect(a).to be_frozen
    sleep 0.01
    ImportSnapshotStore.write(source: 'fidelity', basename: 'Portfolio_Positions_Apr-29-2026', data: { 'positions' => [{ 'symbol' => 'X' }] })
    expect(ImportSnapshotStore.latest(source: 'fidelity')['positions'].size).to eq(1)
  end
end
