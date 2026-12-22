## Why

Cached market data only gets fresher when someone remembers to run `make refresh-all` / `make scheduler`, or wires up cron by hand. That refresh runs symbol-by-symbol in a single process, so ~580 symbols take a long time, and one stuck provider stalls everything behind it. Now that the cache lives in SQLite, which is safe for concurrent writers, we can hand refreshing to a real background job system. It would run on its own every hour, in parallel, with retries and a UI that shows what ran and what failed.

## What Changes

- Add **Sidekiq** (backed by the local Redis) and **sidekiq-cron** for scheduling.
- At the **top of every hour on weekdays** (Mon–Fri, US Eastern; nothing runs on weekends) a coordinator job enqueues **one refresh job per symbol** in `RefreshUniverse` (REGIONS ∪ portfolio ∪ watchlist, ~580 symbols), plus one job for the shared non-symbol data (FRED macro, Stooq indices, earnings calendar).
- Each per-symbol job refreshes only the data that is **due**, judged by its age in the cache:
  - quotes: hourly during US market hours, plus once after the close
  - daily bars: daily
  - FMP fundamentals: daily
  - analyst consensus and company profile: weekly

  This respects provider limits (Alpha Vantage 25/day, Polygon 5/min, FMP 250/day) instead of hammering them every hour.
- Results are written through the existing `MarketDataService.store_cache` and `Providers::CacheStore` paths, i.e. into `data/cache/market_cache.sqlite3` and the provider caches.
- Sidekiq runs **10 workers** (concurrency 10) in one process, started with a new `make sidekiq` target.
- **No duplicate work.** A symbol whose job from the previous hour is still queued or running is skipped, not enqueued again.
- **Per-provider rate limiting** across all 10 workers, so parallelism can't push a provider past its free-tier limit.
- The **running web server picks up rows written by Sidekiq** without a restart. Today it only reads the database at boot.
- **Price alerts move onto Sidekiq.** A `CheckAlertsJob` runs every 15 minutes during US market hours on weekdays. It force-refreshes quotes only for symbols that have active alerts (a handful of calls), evaluates the alerts, and dispatches notifications through the existing `Notifiers`. This replaces the cron/`make scheduler TIER=alerts` setup. `make check-alerts` stays as a manual one-off and runs the same code.
- Mount the **Sidekiq Web UI at `/sidekiq`**, including the Cron tab, and add a **"Sidekiq" link to the menu bar**.
- **BREAKING (dev workflow):** `make run` / `make serve` start the app from a new `config.ru` via Puma (needed to mount Sidekiq Web next to the Sinatra app) instead of `ruby app/main.rb`. Port 4567 and auto-reload are unchanged.
- Redis becomes a runtime dependency **for background refresh only**. The web app still renders from cache when Redis or Sidekiq is down. Only the `/sidekiq` page needs Redis.

## Capabilities

### New Capabilities
- `background-refresh`: an hourly scheduled refresh of cached market data through Sidekiq. It covers:
  - the coordinator that fans jobs out per symbol
  - the rules for when each data type is due
  - concurrency (10 workers) and per-provider rate limits
  - skipping symbols that already have a job pending
  - the web process picking up rows written in the background
- `price-alert-jobs`: price-alert evaluation as a scheduled Sidekiq job (every 15 minutes, weekday market hours), with fresh quotes for alerted symbols only, notification dispatch, and no duplicate notifications for an alert already triggered.
- `sidekiq-admin-ui`: the Sidekiq Web dashboard (with the Cron tab) mounted at `/sidekiq` in the same server, local-only, with session/CSRF protection.

### Modified Capabilities
- `multi-page-navigation`: the menu bar gains a "Sidekiq" item linking to `/sidekiq`.

## Impact

- **Dependencies:** new gems `sidekiq`, `sidekiq-cron` and `sidekiq-throttled`. Redis must be running for the job system; it's already installed and running locally. CI needs no Redis, because jobs are tested in Sidekiq's fake/inline testing mode.
- **New code:**
  - `config.ru`
  - `config/sidekiq.yml` (concurrency, queues, cron schedule)
  - `app/jobs/` (hourly coordinator, per-symbol refresh, global refresh, alert check)
  - `app/alert_checker.rb`: alert evaluation pulled out of `scripts/check_alerts.rb`, shared by the job and the script
  - `app/refresh_tasks.rb`: per-data-type refresh logic, pulled out of `scripts/scheduler.rb` so cron and Sidekiq share one implementation
- **Modified code:**
  - `app/market_data_service.rb`: thread-safe cache writes, and pulling in rows other processes have written
  - `app/cache_db.rb`: a query for rows changed since a given time, plus an index
  - `views/layout.erb`: the "Sidekiq" nav link
  - `Makefile`: the `run`/`serve` targets use `config.ru`; new `sidekiq` target
  - `scripts/scheduler.rb`: now delegates to `RefreshTasks`; the `alerts` tier is removed (Sidekiq owns alerts)
  - `scripts/check_alerts.rb`: thin wrapper around `AlertChecker`
- **Config:**
  - `REDIS_URL`, optional; defaults to a dedicated local Redis DB index
  - `SESSION_SECRET` for the Sidekiq Web session cookie, kept in `.credentials`
- **Docs:** README, AGENTS (architecture, dev commands, gotchas), Instructions, TODO.
- **Unchanged:** the cache-only render contract. Page renders still never call providers; only jobs do.
