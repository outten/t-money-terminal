require 'tzinfo'

# MarketClock — US equity session arithmetic in real America/New_York time.
#
# MarketDataService.market_open? approximates ET with a fixed UTC-5 offset (off
# by an hour during DST). Background refresh needs exact answers: the cron
# schedules already pin America/New_York, and "is this quote older than the last
# close?" must agree with them. Pure functions of an explicit `now`, so every
# rule is testable with a frozen clock.
#
# Holidays are not modelled: a weekday holiday looks like a normal session, which
# costs at most one needless provider call per due symbol.
module MarketClock
  ZONE          = TZInfo::Timezone.get('America/New_York')
  OPEN_MINUTES  = 9 * 60 + 30
  CLOSE_MINUTES = 16 * 60

  module_function

  # Wall-clock Eastern time for `now` (a Time subclass with the right offset).
  def eastern(now = Time.now)
    ZONE.to_local(now)
  end

  def weekday?(now = Time.now)
    (1..5).cover?(eastern(now).wday)
  end

  # Regular session: Mon–Fri 09:30–16:00 ET inclusive.
  def open?(now = Time.now)
    return false unless weekday?(now)
    t = eastern(now)
    (t.hour * 60 + t.min).between?(OPEN_MINUTES, CLOSE_MINUTES)
  end

  # The most recent 16:00 ET weekday close at or before `now`.
  def last_close(now = Time.now)
    day = eastern(now).to_date
    8.times do
      if (1..5).cover?(day.wday)
        close = ZONE.local_time(day.year, day.month, day.day, 16, 0, 0)
        return close if close <= now
      end
      day -= 1
    end
    nil
  end
end
