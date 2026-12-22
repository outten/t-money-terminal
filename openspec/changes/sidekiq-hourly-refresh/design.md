## Context

- **Where cached data lives:**
  - `MarketDataService` keeps quotes, candles, analyst and profile data in memory (`@cache` / `@persistent_cache`) and persists them to SQLite (`data/cache/market_cache.sqlite3`, WAL mode, one row per key, see `app/cache_db.rb`).
  - Provider modules (FMP, Polygon, FRED, News, Stooq, EDGAR) cache to files through `Providers::CacheStore`, which writes atomically with temp-then-rename.
- **How it's refreshed today:**
  - Manually (`make refresh-all`, `make refresh-symbol`, the admin refresh buttons).
  - With `scripts/scheduler.rb --tier=…` from cron, which the user has to set up. That includes price alerts (`--tier=alerts` → `scripts/check_alerts.rb` every 15 min).
  - Price alerts call `MarketDataService.quote`, which serves anything cached within the 1 h TTL. So even a 15-minute cron effectively evaluates alerts against quotes up to an hour old.
  - Both run symbols one after another in a single process.
- **The universe:** `RefreshUniverse.symbols` returns about 580 symbols (REGIONS ∪ portfolio ∪ watchlist).
- **Free-tier provider limits that constrain any refresh:**

  | Provider | Used for | Limit |
  |---|---|---|
  | Tiingo | quotes / history | ~50 req/h, 1,000/day |
  | Alpha Vantage | fallback quotes | 5/min, **25/day** |
  | Finnhub | quote / analyst / profile / news | 60/min |
  | Yahoo | history | unofficial, IP-throttled |
  | Polygon | history | **5/min** (13 s in-process throttle) |
  | FMP | fundamentals | **250/day**, per-symbol paywall with 24 h tombstones |
  | FRED | macro | effectively unlimited |
  | Stooq | indices | polite 1 s |

- **Process model:** the web app is a Sinatra class started with `ruby app/main.rb` (`make run` wraps it in `rerun`). There is no `config.ru`. Redis is installed and running locally.
- **Rendering contract:** page renders are cache-only (`quote_cached`, `signal_for(cached_only: true)`, enforced in `spec/portfolio_perf_spec.rb`). Background jobs are a new source of network calls, and that is allowed. Renders stay cache-only.

## Goals / Non-Goals

**Goals:**
- A Sidekiq cron job runs at minute 0 of every hour, Monday–Friday (US Eastern), and fans out refresh jobs per symbol, plus one job for shared global data.
- Each run refreshes only what is due, so free-tier budgets hold up over a full day.
- 10 concurrent workers, with slow, rate-limited history work unable to starve fast quote refreshes.
- A symbol never has two jobs of the same kind queued or running at once.
- Data written by Sidekiq reaches the running web server without a restart.
- Price alerts evaluated by Sidekiq every 15 minutes during weekday market hours, against freshly fetched quotes for the alerted symbols.
- The Sidekiq Web UI (with the Cron tab) at `/sidekiq`, linked from the menu bar as "Sidekiq".
- One refresh implementation shared by Sidekiq jobs, `scripts/scheduler.rb` and the refresh scripts.

**Non-Goals:**
- Weekend runs. Nothing is scheduled Saturday or Sunday; Friday 17:00 ET is the last run of the week.
- Real-time or intra-hour streaming quotes.
- Authentication for `/sidekiq` beyond binding the server to localhost. The app is a single-user local tool, and multi-user was dropped.
- Starting Sidekiq automatically (launchd, Docker, a process manager). The user starts it manually with `make sidekiq`.
- Moving `Providers::CacheStore` file caches into SQLite.

## Decisions

### 1. Scheduler: Sidekiq + sidekiq-cron
- **Why:** sidekiq-cron stores the schedule in Redis, guarantees that only one Sidekiq process enqueues each tick, and adds a Cron tab to Sidekiq Web, where the job can be paused, enqueued now, or inspected. The schedule is declared in `config/sidekiq.yml` and loaded when Sidekiq boots:
  - `refresh_hourly: { cron: "0 * * * 1-5 America/New_York", class: HourlyRefreshJob }`
  - `check_alerts: { cron: "*/15 9-16 * * 1-5 America/New_York", class: CheckAlertsJob }`
- **Time zone:** outside Rails, sidekiq-cron evaluates cronlines in **UTC** unless the line names a zone. Both entries therefore pin `America/New_York`, which gives correct weekday boundaries and handles DST properly. That's more accurate than the app-wide fixed UTC−5 approximation.
- *Alternatives:*
  - **sidekiq-scheduler:** similar, but sidekiq-cron's Web integration is better maintained.
  - **Sidekiq Enterprise periodic jobs:** paid.
  - **Keep cron + `scheduler.rb`:** no parallelism, no retries, and no UI.

### 2. Fan-out with due-checks in the coordinator, not in the workers
`HourlyRefreshJob` reads `CacheDB#index` once (key → `cached_at`) and the `CacheStore` mtimes, then works out which data types are due for each symbol. It only enqueues jobs for work that is actually due, so a quiet hour after the close enqueues very little.

| Kind | Job / queue | Due when | Providers |
|---|---|---|---|
| `quote` | `RefreshQuoteJob` / `fast` | US market open and the quote is 55+ min old (so an hourly run isn't skipped by clock drift); or the market is closed and the quote predates today's 16:00 ET close | Tiingo → AV → Finnhub → Yahoo (the existing waterfall) |
| `profile`, `analyst` | `RefreshProfileJob` / `fast` | older than 7 days | Finnhub |
| `history` | `RefreshHistoryJob` / `slow` | `candle:SYM:1y` predates today's close (one call slices all 6 periods, via `prefetch_all_historical`) | Yahoo → FMP → Polygon → … |
| `fundamentals` | `RefreshFundamentalsJob` / `slow` | FMP cache older than 24 h and the symbol isn't tombstoned | FMP |
| global | `RefreshGlobalJob` / `fast` (one per hour) | FRED/Stooq older than 24 h; earnings calendar older than 24 h | FRED, Stooq, FMP |

- **Why "per symbol":** the user asked for jobs per symbol. Splitting by kind as well keeps each job short, makes retries targeted, and lets slow and fast work use separate queues. It is still one job per symbol for each kind that is due.
- *Alternative:* one `RefreshSymbolJob` that does everything due for a symbol. Rejected, because a single Polygon-bound history step would block a worker for 13 s or more while that symbol's quote waits.

### 3. Concurrency: 10 workers, slow queue capped at 3
- **Settings:** `config/sidekiq.yml` sets `concurrency: 10` and queues `[fast, 3], [slow, 1]` (weighted).
- **Why the cap:** history and fundamentals jobs mostly wait on the 13 s Polygon throttle and on Yahoo backoffs. Without a cap, all 10 threads could end up sleeping on Polygon. Using sidekiq-throttled, the `slow`-queue job classes share one strategy, `slow_providers: { concurrency: { limit: 3 } }`, which leaves at least 7 workers for quotes.
- *Alternative:* two Sidekiq processes, one per queue. Rejected, because that's more moving parts for a single-user tool.

### 4. Rate limits across 10 threads
- **Short-interval limits:** all 10 workers are threads in one Sidekiq process, so the existing in-process `Providers::Throttle` instances already serialise calls to each provider within it.
- **Daily caps (Alpha Vantage 25/day, FMP 250/day, Tiingo 1,000/day):** a small `ProviderBudget` keeps an atomic Redis counter (`INCR`, with a key that expires at midnight) per provider per day. When a budget is exhausted the call is skipped and the existing waterfall falls through to the next provider. This stops 10 parallel workers from burning a day's Alpha Vantage allowance in the first minute.
- *Alternative:* Sidekiq::Throttled threshold strategies per job class. They throttle *jobs*, but a single quote job may hit 1 to 4 providers, so budgets have to sit at the provider-call level.

### 5. No duplicate jobs
- **Lock:** before enqueuing `(kind, symbol)`, the coordinator runs `SET tmoney:refresh:lock:<kind>:<SYM> 1 NX EX 7200`. If the key already exists, that pair is skipped.
- **Release:** the job deletes the lock on success. During Sidekiq retries the lock is kept (so the next hourly run doesn't add a duplicate); `sidekiq_retries_exhausted` releases it. The 2 h TTL releases the lock if a worker dies.
- **No double-counted rows:** SQLite UPSERT on the primary key, plus the `CacheImporter` rules, mean a key never gets two rows, even if a job somehow runs twice.
- *Alternative:* the sidekiq-unique-jobs gem. It's heavier than a single Redis `SET NX` for one coordinator.

### 6. The web process sees rows written by Sidekiq
- **New sync:** `CacheDB#changed_since(time)` (plus an index on `cached_at`) and `MarketDataService.sync_from_db!`. The sync merges rows whose `cached_at` is newer than a high-water mark into `@cache` / `@persistent_cache` / `@cache_timestamps`.
- **When it runs:** a Sinatra `before` filter calls it at most once every 15 s, which costs one indexed query.
- **Why it's needed:** without this, the web server would keep serving its boot-time snapshot until restarted.
- *Alternative:* drop the in-memory cache and read SQLite on every lookup. Rejected for now, because it's a larger change to a hot path that `portfolio_perf_spec` guards.

### 7. Thread safety in `MarketDataService`
- **Problem:** `store_cache`, the bust methods and `sync_from_db!` mutate class-level hashes, and Sidekiq calls them from 10 threads.
- **Fix:** wrap them in a `Monitor`. Reads stay lock-free; MRI's GVL makes single-key Hash reads safe.
- **Rate-limit timestamps** (`@tiingo_quote_rate_limited_until`, …) are per-process and last-writer-wins, which is acceptable.

### 8. Sidekiq Web inside the same server
- **New files:**
  - `config.ru`: `Rack::URLMap.new('/' => TMoneyTerminal, '/sidekiq' => Sidekiq::Web)`, wrapped in `Rack::Session::Cookie` (Sidekiq Web needs a session for CSRF) with `secret: ENV.fetch('SESSION_SECRET')`
  - `config/puma.rb`: binds `tcp://127.0.0.1:4567`
- **Makefile:** `make run` becomes `rerun -- bundle exec puma -C config/puma.rb`, and `make serve` drops `rerun`.
- **Explicit localhost bind:** Puma binds to all interfaces by default, while Sinatra's dev server binds to localhost. Binding explicitly keeps the unauthenticated `/sidekiq` off the network.
- **Cron tab:** `require 'sidekiq/cron/web'` adds it.
- **Missing `SESSION_SECRET`:** `config.ru` generates a random one per boot and logs a warning. The cost is that UI sessions don't survive restarts.
- *Alternative:* a separate `rackup sidekiq_web.ru` on another port. Rejected, because the menu link would point at a second server the user has to remember to start.

### 9. Menu bar link
Add `<a href="/sidekiq" class="…">Sidekiq</a>` at the end of the `<nav>` in `views/layout.erb`. It's highlighted active under `/sidekiq*`, although Sidekiq Web renders its own layout, so in practice the highlight only matters for consistency. It's a normal link (same tab); Sidekiq Web has its own "Back to App" link set via `Sidekiq::Web.app_url = '/'`.

### 9a. Price alerts on Sidekiq
- **Job:** `CheckAlertsJob` (queue `fast`, guarded by its own `RefreshLock` so runs never overlap) runs on the `*/15 9-16 * * 1-5 America/New_York` schedule.
- **Guard:** the job itself returns early before 09:30 or after 16:00 ET, because the cron hour range is coarser than the session.
- **Each run:**
  1. Loads `AlertsStore.active`.
  2. Busts the live quote cache for the *distinct alerted symbols only* (`refresh_symbol_live_cache!`) and refetches them through the normal waterfall. That's a handful of calls, within every provider budget, and it makes 15-minute alerts meaningful instead of reusing quotes up to an hour old.
  3. Records prices and marks triggered alerts.
  4. Dispatches through `Notifiers`.
- **Shared code:** the evaluation logic moves from `scripts/check_alerts.rb` into `app/alert_checker.rb`, and the script becomes a thin wrapper, so `make check-alerts` keeps working as a manual one-off.
- **No duplicate notifications:** `AlertsStore.mark_triggered` already removes an alert from `active` once it fires. Together with the job lock, a retry or an overlapping run can't notify twice for the same trigger.
- **Scheduler cleanup:** the cron-based `scheduler.rb --tier=alerts` is removed, along with its cron examples in comments, so alerts can't run from two schedulers.
- *Alternative:* chain alerts after the hourly quote refresh. Rejected, because a one-hour alert latency is too coarse during the session.

### 10. Redis connection
`REDIS_URL` defaults to `redis://localhost:6379/2`. That's a dedicated DB index, because other local apps on this machine may use DB 0 and Sidekiq 7+ has no namespaces. It's configured once in `config/sidekiq_boot.rb` for both `configure_server` and `configure_client`.

### 11. Shared refresh logic
A new `app/refresh_tasks.rb` exposes one method per data type: `RefreshTasks.quote(sym)`, `.history(sym)`, `.profile_and_analyst(sym)`, `.fundamentals(sym)`, `.global`, and `.due_kinds(sym, index, now)`. The jobs are thin wrappers around it, and `scripts/scheduler.rb`'s tiers are rewritten to call it, so cron and Sidekiq can't drift apart.

### 12. Boot and tests
- **Boot:** `config/sidekiq_boot.rb` requires the app libraries, not the Sinatra routes, and configures Redis, cron loading and the throttle strategy. Started with `make sidekiq` → `bundle exec sidekiq -r ./config/sidekiq_boot.rb -C config/sidekiq.yml`.
- **Tests:** they use `Sidekiq::Testing.fake!` with `MockRedis` (or stubs) for locks and budgets, so CI doesn't need Redis.

## Risks / Trade-offs

- **[Redis is down]** → No refresh and no alert checks happen (run `make check-alerts` manually if needed) and `/sidekiq` returns an error. Page renders are unaffected because they're cache-only. Coordinator failures appear in Sidekiq's Retries/Dead tabs once Redis is back. Documented in AGENTS gotchas.
- **[SQLite write contention]** (10 Sidekiq threads plus the web process) → Writes are single-row UPSERTs that take milliseconds. Sidekiq threads share one connection behind `CacheDB`'s mutex; WAL plus a 5 s `busy_timeout` covers the other process. To watch for: `SQLite3::BusyException` in the Sidekiq logs.
- **[History backlog]** at ~580 symbols × 13 s Polygon floor ≈ 2 h when Yahoo is throttled → Locks and due-checks spread the backlog over the next 2–3 hourly runs, with no duplicate enqueues. The `/sidekiq` queue sizes make it visible.
- **[Memory]** The Sidekiq process also boots the full cache into memory (tens of MB) → Acceptable for one local process. A later optimisation could skip the boot load in Sidekiq, since jobs mostly write.
- **[Unauthenticated `/sidekiq`]** → Mitigated by binding to 127.0.0.1. If the app is ever exposed, add `Rack::Auth::Basic` around `Sidekiq::Web` in `config.ru` (noted in AGENTS).
- **[Dev workflow change]** (`make run` now runs Puma from `config.ru`) → Same port and same auto-reload. `ruby app/main.rb` keeps working for the app alone, without `/sidekiq`.
- **[Market-hours approximation]** The quote due rule and the alert session guard use the new `MarketClock` (real `America/New_York` time via TZInfo), so they are DST-correct. It has no holiday calendar: on a weekday market holiday the jobs run and find unchanged data. The app-wide cache-TTL helper `MarketDataService.market_open?` still uses the fixed UTC−5 approximation.

## Migration Plan

1. `bundle install` (new gems). Add `SESSION_SECRET` to `.credentials`, and optionally `REDIS_URL`.
2. Make sure Redis is running (`brew services start redis`; it already is locally).
3. Remove any crontab entries for `scheduler.rb --tier=alerts` / `check_alerts.rb`, so alerts don't run twice.
4. `make run` (now Puma) in one terminal and `make sidekiq` in another. The first hourly tick fills in whatever is due. "Enqueue now" on the Cron tab triggers a run immediately.
5. **Rollback:** stop `make sidekiq`. Use `make check-alerts` manually or in cron until Sidekiq is back. Cached data and the cache-only renders are unaffected, and `make scheduler` / `make refresh-all` keep working because they share `RefreshTasks`. Reverting the change restores `ruby app/main.rb`.

## Resolved Questions

- **Schedule:** weekdays only (Mon–Fri, US Eastern) → cron `0 * * * 1-5 America/New_York`.
- **Price alerts:** move to Sidekiq in this change → `CheckAlertsJob` (Decision 9a).
- **Process management:** no launchd; the user runs `make sidekiq` manually.
- **Menu label:** "Sidekiq".

## Open Questions

- None outstanding.

