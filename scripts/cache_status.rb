#!/usr/bin/env ruby
# scripts/cache_status.rb
#
# Print a summary of the on-disk + in-memory cache state.
# Shows the SQLite cache database stats and any leftover legacy JSON files.
# Does NOT start the web server — reads the cache database directly.
#
# Usage:
#   bundle exec ruby scripts/cache_status.rb
#   make cache-status

$LOAD_PATH.unshift File.expand_path('../app', __dir__)

require 'dotenv'
Dotenv.load(
  File.expand_path('../.env',         __dir__),
  File.expand_path('../.credentials', __dir__)
)
require 'market_data_service'

entries = MarketDataService.cache_summary

# SQLite cache database stats
db_path = MarketDataService.cache_db_path
db      = MarketDataService.cache_db

puts
puts "=" * 90
puts "CACHE STATUS REPORT"
puts "=" * 90
puts
puts "Cache Database: #{db_path}"
if db && File.exist?(db_path)
  puts "  Size   : #{(db.size_bytes / 1024.0).round(1)} KB"
  puts "  Entries: #{db.count}"
  db.counts_by_type.sort.each do |type, n|
    puts "    #{type.ljust(12)}: #{n.to_s.rjust(5)}"
  end
else
  puts "  (not found — it is created on first cache write)"
end
puts

# Legacy JSON caches (pre-SQLite). Imported once on first boot; safe to
# delete afterwards.
legacy = [MarketDataService::CACHE_FILE] +
         MarketDataService::LEGACY_HIERARCHICAL_DIRS.keys.map { |d| File.join(MarketDataService::CACHE_DIR, d) }
legacy = legacy.select { |p| File.exist?(p) }
if legacy.any?
  puts "Legacy JSON caches still on disk (already migrated; safe to delete):"
  legacy.each { |p| puts "  #{p}" }
  puts
end

if entries.empty?
  puts "In-memory cache is empty. No entries loaded."
  exit 0
end

puts "-" * 90
puts "IN-MEMORY CACHE ENTRIES (#{entries.size} total)"
puts "-" * 90

col_widths = { key: 32, type: 9, symbol: 7, period: 7, cached_at: 22, status: 6, size: 5 }
header  = format("%-#{col_widths[:key]}s %-#{col_widths[:type]}s %-#{col_widths[:symbol]}s %-#{col_widths[:period]}s %-#{col_widths[:cached_at]}s %-#{col_widths[:status]}s %#{col_widths[:size]}s",
                 'Key', 'Type', 'Symbol', 'Period', 'Cached At', 'Status', 'Size')
puts header
puts '-' * 90

entries.each do |e|
  ts_str = e[:cached_at] ? e[:cached_at].strftime('%Y-%m-%d %H:%M:%S %Z') : '—'
  status = e[:is_stale] ? 'stale' : 'fresh'
  puts format("%-#{col_widths[:key]}s %-#{col_widths[:type]}s %-#{col_widths[:symbol]}s %-#{col_widths[:period]}s %-#{col_widths[:cached_at]}s %-#{col_widths[:status]}s %#{col_widths[:size]}d",
              e[:key][0, col_widths[:key]],
              e[:type],
              e[:symbol] || '—',
              e[:period] || '—',
              ts_str,
              status,
              e[:size])
end

puts '-' * 90
stale_count = entries.count { |e| e[:is_stale] }
fresh_count = entries.size - stale_count
puts "#{fresh_count} fresh, #{stale_count} stale"
