require 'spec_helper'
require 'sidekiq/testing'
require 'tmpdir'
$LOAD_PATH.unshift File.expand_path('../app', __dir__)
require 'market_data_service'
require 'refresh_universe'
require 'jobs'

RSpec.describe AlertChecker do
  around do |ex|
    Dir.mktmpdir do |dir|
      old = [ENV['ALERTS_PATH'], ENV['ALERTS_LOG_PATH']]
      ENV['ALERTS_PATH']     = File.join(dir, 'alerts.json')
      ENV['ALERTS_LOG_PATH'] = File.join(dir, 'alerts_triggered.log')
      ex.run
      ENV['ALERTS_PATH'], ENV['ALERTS_LOG_PATH'] = old
    end
  end

  let(:quote) { { '05. price' => '120.00' } }

  before do
    allow(Notifiers).to receive(:configured_channels).and_return(%w[webhook ntfy])
    allow(Notifiers).to receive(:dispatch).and_return([{ channel: 'webhook', ok: true }, { channel: 'ntfy', ok: true }])
    allow(MarketDataService).to receive(:quote).and_return(quote)
    allow(MarketDataService).to receive(:refresh_symbol_live_cache!)
  end

  it 'busts and fetches only the alerted symbols' do
    AlertsStore.add(symbol: 'AAPL', condition: 'above', threshold: 150)
    AlertsStore.add(symbol: 'AAPL', condition: 'below', threshold: 50)
    AlertsStore.add(symbol: 'MSFT', condition: 'above', threshold: 500)
    described_class.run
    expect(MarketDataService).to have_received(:refresh_symbol_live_cache!).with('AAPL').once
    expect(MarketDataService).to have_received(:refresh_symbol_live_cache!).with('MSFT').once
    expect(MarketDataService).not_to have_received(:refresh_symbol_live_cache!).with('GOOGL')
  end

  it 'triggers once with one notification per channel' do
    AlertsStore.add(symbol: 'AAPL', condition: 'above', threshold: 100)
    first  = described_class.run
    second = described_class.run
    expect(first[:triggered]).to eq(1)
    expect(first[:notified].size).to eq(2)
    expect(second[:active]).to eq(0)
    expect(Notifiers).to have_received(:dispatch).once
  end

  it 'does not re-notify when an overlapping run holds a stale active list' do
    a = AlertsStore.add(symbol: 'AAPL', condition: 'above', threshold: 100)
    allow(AlertsStore).to receive(:active).and_return([a], [a])
    described_class.run
    described_class.run
    expect(Notifiers).to have_received(:dispatch).once
  end

  it 'leaves quiet alerts active and skips unresolvable prices' do
    AlertsStore.add(symbol: 'AAPL', condition: 'above', threshold: 500)
    allow(MarketDataService).to receive(:quote).with('NOPE').and_return(nil)
    AlertsStore.add(symbol: 'NOPE', condition: 'above', threshold: 1)
    s = described_class.run
    expect(s[:triggered]).to eq(0)
    expect(s[:skipped]).to eq(1)
    expect(AlertsStore.active.size).to eq(2)
  end
end

RSpec.describe CheckAlertsJob do
  class FakeLockRedis2
    def initialize; @k = {}; end
    def call(cmd, key, *a)
      case cmd
      when 'SET' then (a.include?('NX') && @k.key?(key)) ? nil : (@k[key] = a.first; 'OK')
      when 'GET' then @k[key]
      when 'DEL' then @k.delete(key) ? 1 : 0
      when 'EXISTS' then @k.key?(key) ? 1 : 0
      end
    end
  end

  before do
    Sidekiq::Testing.fake!
    RefreshLock.client = FakeLockRedis2.new
    allow(AlertChecker).to receive(:run).and_return({ active: 0 })
  end
  after { RefreshLock.reset! }

  it 'is a no-op outside the session' do
    allow(MarketClock).to receive(:open?).and_return(false)
    expect(described_class.new.perform).to eq(:outside_session)
    expect(AlertChecker).not_to have_received(:run)
  end

  it 'runs during the session and releases its lock' do
    allow(MarketClock).to receive(:open?).and_return(true)
    described_class.new.perform
    expect(AlertChecker).to have_received(:run).with(fresh: true)
    expect(RefreshLock.held?('alerts', 'all')).to be false
  end

  it 'does not overlap with a run that holds the lock' do
    allow(MarketClock).to receive(:open?).and_return(true)
    RefreshLock.acquire('alerts', 'all', owner: 'other-jid')
    expect(described_class.new.perform).to eq(:locked)
    expect(AlertChecker).not_to have_received(:run)
  end

  it 'a retry of the same job recognises its own lock' do
    allow(MarketClock).to receive(:open?).and_return(true)
    job = described_class.new
    job.jid = 'abc123'
    RefreshLock.acquire('alerts', 'all', owner: 'abc123')
    job.perform
    expect(AlertChecker).to have_received(:run)
  end
end

RSpec.describe 'make check-alerts path' do
  it 'works with Redis unreachable (AlertChecker never touches Redis)' do
    ENV['REDIS_URL'] = 'redis://127.0.0.1:1/0'
    allow(AlertsStore).to receive(:active).and_return([])
    expect(AlertChecker.run(fresh: true)[:active]).to eq(0)
  ensure
    ENV.delete('REDIS_URL')
  end
end
