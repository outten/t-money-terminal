#!/usr/bin/env ruby
# scripts/import_cache.rb
#
# Load JSON market-data caches (market_cache.json + quotes/, historical/,
# analyst/, profiles/) into the SQLite cache at data/cache/market_cache.sqlite3.
#
# Duplicates are never loaded: one row per cache key, the newest copy across
# sources wins, and anything identical to or older than what's already in the
# database is skipped. Re-running is safe — a second run writes nothing.
#
# Usage:
#   make import-cache                          # import from data/cache/
#   make import-cache SOURCE=/path/to/cache    # e.g. a restored Time Machine copy
#   make import-cache DRY_RUN=1                # report only, write nothing
#
#   bundle exec ruby scripts/import_cache.rb [--source DIR] [--dry-run]
#
# A running web server keeps its in-memory copy until it restarts; restart it
# after importing to serve the new rows.

$LOAD_PATH.unshift File.expand_path('../app', __dir__)

require 'optparse'
require 'dotenv'
Dotenv.load(
  File.expand_path('../.env',         __dir__),
  File.expand_path('../.credentials', __dir__)
)
require 'market_data_service'

options = { source: nil, dry_run: false }
OptionParser.new do |o|
  o.banner = 'Usage: import_cache.rb [--source DIR] [--dry-run]'
  o.on('--source DIR', 'Directory holding market_cache.json and/or quotes/, historical/, analyst/, profiles/') { |v| options[:source] = v }
  o.on('--dry-run', 'Report what would be imported without writing') { options[:dry_run] = true }
end.parse!

source = File.expand_path(options[:source] || MarketDataService::CACHE_DIR)
abort "Source directory not found: #{source}" unless Dir.exist?(source)

db = MarketDataService.cache_db or abort 'Cache database is disabled (RACK_ENV=test without MARKET_CACHE_DB).'
before = db.count

puts "Importing JSON caches#{' (dry run)' if options[:dry_run]}"
puts "  From : #{source}"
puts "  Into : #{db.path} (#{before} entries)"
puts

started = Time.now
r = CacheImporter.run(db: db, source_dir: source, dry_run: options[:dry_run])

would = options[:dry_run] ? ' (would be)' : ''
puts "  Files scanned          : #{r.files_scanned}"
puts "  Entries found          : #{r.entries_found}"
puts "  Duplicates across files: #{r.source_duplicates}  (newest copy kept)"
puts "  Invalid / skipped      : #{r.invalid}"
puts "  Already in DB, same    : #{r.unchanged}"
puts "  Already in DB, newer   : #{r.stale}"
puts "  Inserted#{would}".ljust(25) + ": #{r.inserted}"
puts "  Updated#{would}".ljust(25) + ": #{r.updated}"
puts
puts "  Database now: #{db.count} entries (was #{before}) — #{(Time.now - started).round(2)}s"
puts '  Restart the web server to serve newly imported rows.' if !options[:dry_run] && r.written.positive?
