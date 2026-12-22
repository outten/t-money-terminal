require 'time'
require_relative 'alerts_store'
require_relative 'market_data_service'
require_relative 'notifiers'

# Evaluates every active price alert against a current quote and notifies once
# per trigger. Shared by `make check-alerts` (scripts/check_alerts.rb) and the
# Sidekiq CheckAlertsJob.
#
# Safe to run repeatedly or concurrently: AlertsStore.mark_triggered returns
# nil for an alert that already fired, and only the run that gets the alert
# back dispatches notifications.
module AlertChecker
  module_function

  # fresh: bust the live quote cache for the alerted symbols (only) first, so
  # the price is current rather than up to a TTL old.
  # Returns { active:, triggered:, skipped:, notified: [{symbol:, channel:, ok:}] }.
  def run(fresh: true, out: ->(_line) {})
    active = AlertsStore.active
    summary = { active: active.length, triggered: 0, skipped: 0, notified: [] }
    return summary if active.empty?

    channels = Notifiers.configured_channels
    out.call(channels.empty? ? 'No notification channels configured; triggered alerts only land in data/alerts_triggered.log.' :
                               "Notification channels: #{channels.join(', ')}")

    active.map { |a| a[:symbol] }.uniq.each { |sym| MarketDataService.refresh_symbol_live_cache!(sym) } if fresh

    active.each do |alert|
      symbol, condition, threshold = alert[:symbol], alert[:condition], alert[:threshold].to_f
      quote = (MarketDataService.quote(symbol) rescue nil)
      price = (quote && (quote['05. price'] || quote[:price])).to_f
      if price <= 0
        out.call("#{symbol}: could not resolve price — skipping.")
        summary[:skipped] += 1
        next
      end

      AlertsStore.record_price(alert[:id], price)
      hit = (condition == 'above' && price >= threshold) || (condition == 'below' && price <= threshold)
      unless hit
        out.call("· quiet      #{symbol}  #{condition} #{threshold.round(2)}  (now $#{price.round(2)})")
        next
      end

      fired = AlertsStore.mark_triggered(alert[:id], price)
      next unless fired # fired by an overlapping run or removed meanwhile

      summary[:triggered] += 1
      out.call("✔ TRIGGERED  #{symbol}  #{condition} #{threshold.round(2)}  (now $#{price.round(2)})")
      Notifiers.dispatch(fired).each do |r|
        summary[:notified] << { symbol: symbol, channel: r[:channel], ok: r[:ok] }
        out.call(r[:ok] ? "  → notified via #{r[:channel]}" : "  ! #{r[:channel]} failed: #{r[:error]}")
      end
    end
    summary
  end
end
