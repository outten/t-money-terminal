require 'spec_helper'
$LOAD_PATH.unshift File.expand_path('../app', __dir__)
require 'market_data_service'
require 'provider_budget'

RSpec.describe ProviderBudget do
  # Minimal RedisClient stand-in: INCR / EXPIRE / GET.
  class FakeRedis
    attr_reader :ttls
    def initialize; @h = Hash.new(0); @ttls = {}; end
    def call(cmd, key, arg = nil)
      case cmd
      when 'INCR'   then @h[key] += 1
      when 'EXPIRE' then @ttls[key] = arg
      when 'GET'    then @h.key?(key) ? @h[key].to_s : nil
      end
    end
  end

  let(:redis) { FakeRedis.new }
  let(:day1)  { Time.new(2026, 3, 4, 10, 0, 0) }

  before { described_class.client = redis }
  after  { described_class.reset! }

  it 'allows calls up to the limit then refuses' do
    25.times { expect(described_class.allow?(:alpha_vantage, now: day1)).to be true }
    expect(described_class.allow?(:alpha_vantage, now: day1)).to be false
    expect(described_class.used(:alpha_vantage, now: day1)).to eq(26)
  end

  it 'sets a TTL on first use only' do
    described_class.allow?(:fmp, now: day1)
    described_class.allow?(:fmp, now: day1)
    expect(redis.ttls.size).to eq(1)
  end

  it 'counts providers independently and resets on a new local day' do
    25.times { described_class.allow?(:alpha_vantage, now: day1) }
    expect(described_class.allow?(:alpha_vantage, now: day1)).to be false
    expect(described_class.allow?(:fmp, now: day1)).to be true
    expect(described_class.allow?(:alpha_vantage, now: day1 + 86_400)).to be true
  end

  it 'allows unknown providers and fails open when Redis errors' do
    expect(described_class.allow?(:yahoo, now: day1)).to be true
    boom = Object.new
    def boom.call(*) = raise(StandardError, 'down')
    described_class.client = boom
    expect(described_class.allow?(:tiingo, now: day1)).to be true
  end

  it 'is a no-op in the test env without a client' do
    described_class.reset!
    expect(described_class.allow?(:alpha_vantage)).to be true
  end

  describe 'call-site guards' do
    before { MarketDataService.clear_all_caches! }

    it 'skips Alpha Vantage when its budget is spent so the waterfall moves on' do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('ALPHA_VANTAGE_API_KEY').and_return('k')
      allow(ProviderBudget).to receive(:allow?).with(:alpha_vantage).and_return(false)
      expect(Net::HTTP).not_to receive(:get_response)
      expect(MarketDataService.send(:fetch_from_alpha_vantage, 'AAPL')).to be_nil
    end

    it 'skips Tiingo quotes when its budget is spent' do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('TIINGO_API_KEY').and_return('k')
      allow(ProviderBudget).to receive(:allow?).with(:tiingo).and_return(false)
      expect(Net::HTTP).not_to receive(:start)
      expect(MarketDataService.send(:fetch_from_tiingo_quote, 'AAPL')).to be_nil
    end

    it 'skips FMP requests when its budget is spent' do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('FMP_API_KEY').and_return('k')
      allow(ProviderBudget).to receive(:allow?).with(:fmp).and_return(false)
      expect(Providers::HttpClient).not_to receive(:get_json)
      expect(Providers::FmpService.send(:request, '/stable/x', symbol: 'AAPL')).to be_nil
    end
  end
end
