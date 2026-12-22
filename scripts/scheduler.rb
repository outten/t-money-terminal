#!/usr/bin/env ruby
# scripts/scheduler.rb
#
# Manual / ad-hoc tiered cache refresh. The hourly background refresh now runs
# in Sidekiq (`make sidekiq`); this script remains for one-off runs and cron
# users. Both share the per-symbol logic in app/refresh_tasks.rb.
#
#   Tier            What it refreshes
#   ──────────────  ─────────────────────────────────────────────────────
#   quotes          Live prices for REGIONS + watchlist + portfolio
#   fundamentals    FMP key metrics, ratios, DCF, earnings
#   analyst         Finnhub analyst consensus + company profile
#   macro           FRED, Stooq, news
#   all             everything
#
# Price alerts are evaluated by Sidekiq (CheckAlertsJob); run
# `make check-alerts` for a one-off evaluation.
#
# Usage:
#   bundle exec ruby scripts/scheduler.rb --tier=quotes
#   make scheduler TIER=macro

$LOAD_PATH.unshift File.expand_path('../app', __dir__)

require 'dotenv'
Dotenv.load(
  File.expand_path('../.env',         __dir__),
  File.expand_path('../.credentials', __dir__)
)

require 'optparse'
require 'date'
require 'time'

require 'market_data_service'
require 'providers'
require 'symbol_index'
require 'watchlist_store'
require 'portfolio_store'
require 'alerts_store'
require 'refresh_universe'
require 'market_clock'
require 'refresh_tasks'

VALID_TIERS = %w[quotes fundamentals analyst macro all].freeze

opts = { tier: nil, force: false }
OptionParser.new do |o|
  o.banner = 'Usage: scheduler.rb --tier=<quotes|fundamentals|analyst|macro|all> [--force]'
  o.on('--tier=TIER', VALID_TIERS, "Which tier to refresh (#{VALID_TIERS.join('|')})") { |v| opts[:tier] = v }
  o.on('--force',     'Run even outside market hours where applicable')              { opts[:force] = true }
end.parse!

unless opts[:tier]
  warn 'scheduler.rb: --tier is required'
  exit 64
end

# Single source of truth for the symbol set lives in RefreshUniverse.
# Scheduler historically iterated `SymbolIndex.symbols + portfolio +
# watchlist`, which transitively pulled in extensions + curated. Preserve
# that behaviour here so an existing cron job's per-tick budget doesn't
# silently shrink.
def universe
  RefreshUniverse.symbols(include_extensions: true, include_curated: true)
end

def market_hours?
  MarketClock.open?
end

def log(msg)
  puts "[#{Time.now.iso8601}] #{msg}"
end

def run_quotes(force:)
  unless force || market_hours?
    log 'quotes: market closed, skipping (use --force to override).'
    return
  end
  syms = universe
  log "quotes: refreshing #{syms.size} symbol(s)"
  syms.each do |sym|
    RefreshTasks.quote(sym)
    sleep 0.5 # gentle pacing to avoid bursting any single provider
  end
  log 'quotes: done'
end

def run_fundamentals(*)
  return log('fundamentals: FMP_API_KEY not set, skipping') unless ENV['FMP_API_KEY'] && !ENV['FMP_API_KEY'].empty?

  syms = RefreshTasks.fundamentals_universe
  log "fundamentals: refreshing #{syms.size} symbol(s)"
  syms.each do |sym|
    RefreshTasks.fundamentals(sym)
    sleep 1
  end
  log 'fundamentals: done'
end

def run_analyst(*)
  return log('analyst: FINNHUB_API_KEY not set, skipping') unless ENV['FINNHUB_API_KEY'] && !ENV['FINNHUB_API_KEY'].empty?

  syms = universe
  log "analyst: refreshing #{syms.size} symbol(s)"
  syms.each do |sym|
    RefreshTasks.profile_and_analyst(sym)
    sleep 2 # Finnhub is 60/min — 2s pacing is conservative
  end
  log 'analyst: done'
end

def run_macro(*)
  log 'macro: FRED, Stooq, news'
  RefreshTasks.global(include_news: true)
  log 'macro: done'
end

case opts[:tier]
when 'quotes'        then run_quotes(force: opts[:force])
when 'fundamentals'  then run_fundamentals
when 'analyst'       then run_analyst
when 'macro'         then run_macro
when 'all'
  run_quotes(force: true)
  run_fundamentals
  run_analyst
  run_macro
end
