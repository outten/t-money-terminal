source 'https://rubygems.org'
gem 'sinatra'
gem 'puma'
gem 'rerun'
gem 'rspec'
gem 'rack-test'
gem 'dotenv'
gem 'ostruct'
# csv is no longer a default gem starting with Ruby 3.4; needed by /api/export.
gem 'csv'
# SQLite backs MarketDataService's cache (app/cache_db.rb).
gem 'sqlite3'

# Background refresh (openspec: sidekiq-hourly-refresh). Needs a local Redis.
gem 'sidekiq'
gem 'connection_pool', '< 3' # Sidekiq 7.3 breaks on connection_pool 3.x (Poller#initial_wait ArgumentError)
gem 'sidekiq-cron'
gem 'sidekiq-throttled'

group :test do
  gem 'mock_redis'
end
# Real US Eastern time (DST-correct) for market-clock decisions (app/market_clock.rb).
gem 'tzinfo'
