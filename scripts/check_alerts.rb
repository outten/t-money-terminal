#!/usr/bin/env ruby
# scripts/check_alerts.rb — one-off evaluation of every active price alert
# (`make check-alerts`). Needs no Redis. The same logic runs every 15 minutes
# during market hours in Sidekiq (CheckAlertsJob); see app/alert_checker.rb.
# Triggered alerts are appended to `data/alerts_triggered.log`.

$LOAD_PATH.unshift(File.expand_path('../../app', __FILE__))

require 'dotenv'
Dotenv.load(File.expand_path('../../.credentials', __FILE__))

require 'alert_checker'

summary = AlertChecker.run(fresh: true, out: ->(line) { puts "[check_alerts] #{line}" })
if summary[:active].zero?
  puts '[check_alerts] No active alerts.'
else
  puts "[check_alerts] Done — #{summary[:triggered]} triggered, #{summary[:skipped]} skipped of #{summary[:active]}."
end
