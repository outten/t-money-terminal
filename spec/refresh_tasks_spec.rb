require 'spec_helper'
require 'rack/test'
$LOAD_PATH.unshift File.expand_path('../app', __dir__)
require 'market_data_service'
require 'market_clock'
require 'refresh_tasks'

RSpec.describe RefreshTasks do
  # Wed 2026-03-04 11:00 ET (EST, UTC-5) — market open.
  let(:open_now)   { Time.utc(2026, 3, 4, 16, 0) }
  # Wed 2026-03-04 20:00 ET — market closed, after the close.
  let(:closed_now) { Time.utc(2026, 3, 5, 1, 0) }
  # Saturday 2026-03-07 12:00 ET.
  let(:weekend)    { Time.utc(2026, 3, 7, 17, 0) }
  let(:no_env)     { {} }
  let(:no_files)   { ->(_ns, _key) { nil } }
  let(:no_wall)    { ->(_sym) { false } }

  def due(sym, index, now, env: no_env, eligible: nil, files: no_files)
    described_class.due_kinds(sym, index: index, now: now, env: env,
                              fundamentals_eligible: eligible,
                              file_cached_at: files, paywalled: no_wall)
  end

  describe 'quote' do
    it 'is due when missing' do
      expect(due('AAPL', {}, open_now)).to include('quote')
    end

    it 'is due at 55+ minutes old during market hours' do
      idx = { 'AAPL' => [nil, open_now - 56 * 60] }
      expect(due('AAPL', idx, open_now)).to include('quote')
    end

    it 'is not due when fresh during market hours' do
      idx = { 'AAPL' => [nil, open_now - 10 * 60] }
      expect(due('AAPL', idx, open_now)).not_to include('quote')
    end

    it 'is not due after close if cached after the close' do
      idx = { 'AAPL' => [nil, Time.utc(2026, 3, 4, 21, 5)] }
      expect(due('AAPL', idx, closed_now)).not_to include('quote')
    end

    it 'is due after close if the cached quote predates the close' do
      idx = { 'AAPL' => [nil, Time.utc(2026, 3, 4, 20, 0)] }
      expect(due('AAPL', idx, closed_now)).to include('quote')
    end

    it 'is not due on a weekend once Friday close is captured' do
      idx = { 'AAPL' => [nil, Time.utc(2026, 3, 6, 21, 30)] }
      expect(due('AAPL', idx, weekend)).not_to include('quote')
    end
  end

  describe 'history' do
    it 'is due when missing and not due when cached after the last settled close' do
      expect(due('AAPL', {}, closed_now)).to include('history')
      idx = { 'candle:AAPL:1y' => [nil, closed_now - 60] }
      expect(due('AAPL', idx, closed_now)).not_to include('history')
    end
  end

  describe 'profile' do
    it 'is never due without Finnhub unless the symbol is a hardcoded ETF profile' do
      expect(due('AAPL', {}, open_now)).not_to include('profile')
    end

    it 'is due with Finnhub when profile is older than 7 days' do
      env = { 'FINNHUB_API_KEY' => 'x' }
      idx = { 'profile:AAPL' => [nil, open_now - 8 * 86_400],
              'analyst:AAPL' => [nil, open_now - 60] }
      expect(due('AAPL', idx, open_now, env: env)).to include('profile')
    end

    it 'is not due with Finnhub when both are fresh' do
      env = { 'FINNHUB_API_KEY' => 'x' }
      idx = { 'profile:AAPL' => [nil, open_now - 60], 'analyst:AAPL' => [nil, open_now - 60] }
      expect(due('AAPL', idx, open_now, env: env)).not_to include('profile')
    end
  end

  describe 'fundamentals' do
    let(:env) { { 'FMP_API_KEY' => 'x' } }

    it 'is due when eligible and the FMP cache is empty' do
      expect(due('AAPL', {}, open_now, env: env)).to include('fundamentals')
    end

    it 'is skipped without an FMP key' do
      expect(due('AAPL', {}, open_now)).not_to include('fundamentals')
    end

    it 'is skipped when not in the eligible set' do
      expect(due('AAPL', {}, open_now, env: env, eligible: Set['MSFT'])).not_to include('fundamentals')
    end

    it 'is skipped for paywalled symbols' do
      kinds = described_class.due_kinds('AAPL', index: {}, now: open_now, env: env,
                                        file_cached_at: no_files, paywalled: ->(_s) { true })
      expect(kinds).not_to include('fundamentals')
    end

    it 'is skipped when the FMP cache is under 24h old' do
      files = ->(ns, key) { ns == 'fmp' && key == 'key_metrics_AAPL_1' ? open_now - 3600 : nil }
      expect(due('AAPL', {}, open_now, env: env, files: files)).not_to include('fundamentals')
    end
  end

  describe '.global_due?' do
    it 'is due when the Stooq cache is empty' do
      expect(described_class.global_due?(now: open_now, env: no_env, file_cached_at: no_files)).to be true
    end

    it 'is not due when Stooq is fresh and no keys are configured' do
      files = ->(ns, _k) { ns == 'stooq' ? open_now - 600 : nil }
      expect(described_class.global_due?(now: open_now, env: no_env, file_cached_at: files)).to be false
    end
  end
end
