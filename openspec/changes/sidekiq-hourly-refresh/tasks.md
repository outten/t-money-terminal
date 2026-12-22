## 1. Dependencies & configuration

- [x] 1.1 Add `sidekiq`, `sidekiq-cron`, `sidekiq-throttled` (and `mock_redis` in the test group) to the Gemfile; `bundle install`; confirm Gemfile.lock resolves for both `arm64-darwin` and `x86_64-linux`
- [x] 1.2 Create `config/sidekiq.yml`: `concurrency: 10`, weighted queues `fast` (3) / `slow` (1), and the cron schedule `refresh_hourly: { cron: "0 * * * 1-5 America/New_York", class: HourlyRefreshJob }` + `check_alerts: { cron: "*/15 9-16 * * 1-5 America/New_York", class: CheckAlertsJob }`
- [x] 1.3 Create `config/sidekiq_boot.rb`: load `.env` / `.credentials`, configure Redis from `REDIS_URL` (default `redis://localhost:6379/2`) for server and client, require app libs and `app/jobs/*`, register the `slow_providers` throttle strategy (concurrency 3), load the cron schedule on server boot
- [x] 1.4 Document `REDIS_URL` and `SESSION_SECRET` in CREDENTIALS.md; add `SESSION_SECRET` to the local `.credentials`

## 2. Shared refresh logic

- [x] 2.1 Create `app/refresh_tasks.rb` with `RefreshTasks.quote`, `.history`, `.profile_and_analyst`, `.fundamentals`, `.global`, wrapping the existing `MarketDataService` / `Providers::*` calls currently inlined in `scripts/scheduler.rb`
- [x] 2.2 Implement `RefreshTasks.due_kinds(symbol, index:, now:)` per the cadence table (quote market-hours / post-close rule, history vs. last close, profile/analyst 7 days, fundamentals 24 h + FMP tombstone check) and `RefreshTasks.global_due?(now:)`
- [x] 2.3 Rewrite `scripts/scheduler.rb` tiers to call `RefreshTasks`; remove the `alerts` tier and its cron examples from the header comment; verify `make scheduler TIER=quotes` still runs and `TIER=alerts` is rejected
- [x] 2.4 Specs for `due_kinds` / `global_due?` covering every scenario under "Data kinds refresh on their own cadence" (frozen clock, synthetic `cached_at` index)

## 3. Cache database & cross-process sync

- [x] 3.1 Add an index on `cache_entries(cached_at)` and `CacheDB#changed_since(time)` returning rows newer than `time`
- [x] 3.2 Add a `Monitor` around in-memory cache mutation in `MarketDataService` (`store_cache`, bust methods, `load_from_disk`, sync)
- [x] 3.3 Implement `MarketDataService.sync_from_db!` (high-water mark on `cached_at`, merges into `@cache` / `@persistent_cache` / `@cache_timestamps`) and call it from a Sinatra `before` filter at most every 15 s
- [x] 3.4 Specs: a row written by a second `CacheDB` handle shows up after `sync_from_db!`; the filter is rate-limited to once per 15 s; `portfolio_perf_spec` still passes (no provider calls on render)

## 4. Provider budgets

- [x] 4.1 Create `app/provider_budget.rb`: per-provider daily counters in Redis (`INCR` + expire at local midnight); `ProviderBudget.allow?(:alpha_vantage)` etc., with limits AV 25, FMP 240, Tiingo 950; no-op (always allow) when Redis is unavailable or in the test env unless opted in
- [x] 4.2 Guard the Alpha Vantage, Tiingo and FMP call sites with `ProviderBudget.allow?`, so an exhausted budget returns nil and the waterfall falls through
- [x] 4.3 Specs with MockRedis: budget exhaustion skips the provider and the next provider is tried; counters reset after expiry

## 5. Jobs

- [x] 5.1 Create `app/jobs/refresh_lock.rb`: `acquire(kind, symbol)` via `SET NX EX 7200`, `release`; the lock is kept across Sidekiq retries and released on success or when retries are exhausted
- [x] 5.2 Create `RefreshQuoteJob` and `RefreshProfileJob` (queue `fast`), and `RefreshHistoryJob` and `RefreshFundamentalsJob` (queue `slow`, `sidekiq_throttle_as :slow_providers`), each calling `RefreshTasks` and releasing its lock
- [x] 5.3 Create `RefreshGlobalJob` (queue `fast`) for FRED / Stooq / earnings calendar, with its own lock
- [x] 5.4 Create `HourlyRefreshJob`: read `CacheDB#index` once, iterate `RefreshUniverse.symbols`, enqueue only due kinds whose lock was acquired, enqueue `RefreshGlobalJob` if due, log a summary (symbols scanned, jobs enqueued per kind, skipped as locked)
- [x] 5.5 Specs (`Sidekiq::Testing.fake!` + MockRedis): coordinator enqueues per due (symbol, kind); nothing due → nothing enqueued; locked pair skipped; lock released after a job succeeds, kept while it retries after a raise, released when retries are exhausted; a provider failure leaves the existing row unchanged
- [x] 5.6 Spec that loading `config/sidekiq.yml` yields concurrency 10, the `0 * * * 1-5 America/New_York` and `*/15 9-16 * * 1-5 America/New_York` cron entries, and (via Fugit) no Saturday/Sunday occurrences and correct Eastern-time hours across a DST boundary

## 6. Price alerts on Sidekiq

- [x] 6.1 Extract the evaluation loop from `scripts/check_alerts.rb` into `app/alert_checker.rb` (`AlertChecker.run(fresh: true)` → summary hash); make the script a thin wrapper so `make check-alerts` keeps working without Redis
- [x] 6.2 In `AlertChecker`, bust the live quote cache (`refresh_symbol_live_cache!`) for the distinct alerted symbols only, then fetch quotes via the waterfall before evaluating
- [x] 6.3 Create `CheckAlertsJob` (queue `fast`, `RefreshLock` on kind `alerts` so runs never overlap, early return outside 09:30–16:00 ET) calling `AlertChecker.run`
- [x] 6.4 Specs: only alerted symbols are fetched; a fresh price triggers an alert once with one notification per channel; a retried or overlapping run sends no second notification; the job is a no-op outside the session; `make check-alerts` path works with Redis stubbed unavailable

## 7. Web server, Sidekiq Web & menu link

- [x] 7.1 Create `config/puma.rb` binding `tcp://127.0.0.1:4567`
- [x] 7.2 Create `config.ru`: `Rack::Session::Cookie` (secret from `SESSION_SECRET`, or a generated per-boot secret with a warning), `require 'sidekiq/web'` + `'sidekiq/cron/web'`, `Sidekiq::Web.app_url = '/'`, `Rack::URLMap` with `/` → `TMoneyTerminal` and `/sidekiq` → `Sidekiq::Web`
- [x] 7.3 Update the Makefile: `run`/`dev` → `bundle exec rerun -- bundle exec puma -C config/puma.rb`; `serve` → `bundle exec puma -C config/puma.rb`; new `sidekiq` target → `bundle exec sidekiq -r ./config/sidekiq_boot.rb -C config/sidekiq.yml`; add to `.PHONY`; make sure `.rerun` watches `config/`
- [x] 7.4 Add the "Sidekiq" link to `/sidekiq` at the end of `<nav>` in `views/layout.erb`, active when the path starts with `/sidekiq`
- [x] 7.5 Specs: the layout renders the Sidekiq link on a representative page; `config.ru` maps `/` to the app (rack-test GET `/dashboard` → 200) and `/sidekiq` to `Sidekiq::Web` (route-mapping assertion, no Redis needed)

## 8. Verification & docs

- [x] 8.1 Full suite green (`make test`); CI needs no Redis
- [ ] 8.2 Manual run: `make run` + `make sidekiq`; open `/sidekiq` from the Sidekiq menu link; confirm both cron entries on the Cron tab; click "Enqueue now" on the hourly refresh; confirm about 10 busy workers, ≤ 3 slow jobs at a time, rows' `cached_at` advancing in `make cache-status`, and `/portfolio` showing updated prices without a restart
- [ ] 8.3 Create a test alert just below/above the current price during market hours, "Enqueue now" on `check_alerts`, and confirm exactly one notification plus a `data/alerts_triggered.log` entry
- [x] 8.4 Remove any personal crontab entries for `scheduler.rb --tier=alerts` / `check_alerts.rb`
- [x] 8.5 Confirm port 4567 is not reachable via the machine's LAN IP
- [x] 8.6 Confirm the app still renders with Redis stopped (`brew services stop redis`), then restart Redis
- [x] 8.7 Update README (run instructions, Sidekiq page, alerts now via Sidekiq), AGENTS (dev commands, background-refresh architecture, Redis/Sidekiq gotchas, test count), Instructions.md (weekday hourly refresh + 15-min alerts; start with `make sidekiq`), TODO (shipped entry)
