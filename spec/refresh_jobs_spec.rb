require 'spec_helper'
require 'sidekiq/testing'
$LOAD_PATH.unshift File.expand_path('../app', __dir__)
require 'market_data_service'
require 'refresh_universe'
require 'jobs'

class FakeLockRedis
  def initialize; @keys = {}; end
  def call(cmd, key, *args)
    case cmd
    when 'SET'    then (args.include?('NX') && @keys.key?(key)) ? nil : (@keys[key] = args.first; 'OK')
    when 'DEL'    then @keys.delete(key) ? 1 : 0
    when 'EXISTS' then @keys.key?(key) ? 1 : 0
    end
  end
end

RSpec.describe 'refresh jobs' do
  before do
    Sidekiq::Testing.fake!
    Sidekiq::Worker.clear_all
    RefreshLock.client = FakeLockRedis.new
    allow(RefreshUniverse).to receive(:symbols).and_return(%w[AAPL MSFT])
    allow(MarketDataService).to receive(:cache_db).and_return(nil)
    allow(RefreshTasks).to receive(:fundamentals_universe).and_return(Set.new)
    allow(RefreshTasks).to receive(:global_due?).and_return(false)
  end
  after { RefreshLock.reset! }

  describe HourlyRefreshJob do
    it 'enqueues one job per due (symbol, kind)' do
      allow(RefreshTasks).to receive(:due_kinds) { |sym, **| sym == 'AAPL' ? %w[quote history] : %w[quote] }
      summary = described_class.plan_and_enqueue
      expect(summary[:enqueued]).to eq('quote' => 2, 'history' => 1)
      expect(RefreshQuoteJob.jobs.map { |j| j['args'] }).to contain_exactly(['AAPL'], ['MSFT'])
      expect(RefreshHistoryJob.jobs.size).to eq(1)
      expect(RefreshQuoteJob.jobs.first['queue']).to eq('fast')
      expect(RefreshHistoryJob.jobs.first['queue']).to eq('slow')
    end

    it 'enqueues nothing when nothing is due' do
      allow(RefreshTasks).to receive(:due_kinds).and_return([])
      expect(described_class.plan_and_enqueue[:enqueued]).to eq({})
      expect(Sidekiq::Worker.jobs).to be_empty
    end

    it 'skips a (kind, symbol) whose lock is held' do
      allow(RefreshTasks).to receive(:due_kinds).and_return(%w[quote])
      RefreshLock.acquire('quote', 'AAPL')
      summary = described_class.plan_and_enqueue
      expect(summary[:enqueued]).to eq('quote' => 1)
      expect(summary[:skipped_locked]).to eq(1)
      expect(RefreshQuoteJob.jobs.map { |j| j['args'] }).to eq([['MSFT']])
    end

    it 'does not enqueue duplicates when run twice' do
      allow(RefreshTasks).to receive(:due_kinds).and_return(%w[quote])
      described_class.plan_and_enqueue
      described_class.plan_and_enqueue
      expect(RefreshQuoteJob.jobs.size).to eq(2)
    end

    it 'enqueues the global job once when due' do
      allow(RefreshTasks).to receive(:due_kinds).and_return([])
      allow(RefreshTasks).to receive(:global_due?).and_return(true)
      described_class.plan_and_enqueue
      described_class.plan_and_enqueue
      expect(RefreshGlobalJob.jobs.size).to eq(1)
    end
  end

  describe 'job locks' do
    it 'releases the lock after success' do
      allow(RefreshTasks).to receive(:quote).and_return(true)
      RefreshLock.acquire('quote', 'AAPL')
      RefreshQuoteJob.new.perform('AAPL')
      expect(RefreshLock.held?('quote', 'AAPL')).to be false
    end

    it 'releases the lock when the provider yields no data (existing row stays)' do
      allow(RefreshTasks).to receive(:quote).and_return(false)
      RefreshLock.acquire('quote', 'AAPL')
      expect { RefreshQuoteJob.new.perform('AAPL') }.not_to raise_error
      expect(RefreshLock.held?('quote', 'AAPL')).to be false
    end

    it 'keeps the lock while a failing job retries' do
      allow(RefreshTasks).to receive(:quote).and_raise('boom')
      RefreshLock.acquire('quote', 'AAPL')
      expect { RefreshQuoteJob.new.perform('AAPL') }.to raise_error('boom')
      expect(RefreshLock.held?('quote', 'AAPL')).to be true
    end

    it 'releases the lock when retries are exhausted' do
      RefreshLock.acquire('quote', 'AAPL')
      RefreshQuoteJob.sidekiq_retries_exhausted_block.call({ 'args' => ['AAPL'] }, RuntimeError.new('x'))
      expect(RefreshLock.held?('quote', 'AAPL')).to be false
    end
  end

  it 'a failed provider fetch leaves the stored row unchanged' do
    MarketDataService.clear_all_caches!
    MarketDataService.send(:store_cache, 'AAPL', { '05. price' => '1.00' })
    allow(MarketDataService).to receive(:try_providers).and_return(nil)
    RefreshTasks.quote('AAPL')
    expect(MarketDataService.quote_cached('AAPL')).to include('05. price' => '1.00')
  end

  it 'routes the two slow jobs through the shared throttle' do
    expect(Sidekiq::Throttled::Registry.get(:slow_providers)).not_to be_nil
    shared = Sidekiq::Throttled::Registry.get(:slow_providers)
    expect(Sidekiq::Throttled::Registry.get('RefreshHistoryJob')).to equal(shared)
    expect(Sidekiq::Throttled::Registry.get('RefreshFundamentalsJob')).to equal(shared)
  end
end
