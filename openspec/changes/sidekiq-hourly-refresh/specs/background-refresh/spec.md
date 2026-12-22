## ADDED Requirements

### Requirement: Hourly refresh coordinator
The system SHALL run a scheduled coordinator job via Sidekiq at minute 0 of every hour, Monday through Friday, in US Eastern time. No coordinator run SHALL be scheduled on Saturday or Sunday. The coordinator SHALL determine, for every symbol returned by `RefreshUniverse.symbols`, which cached data kinds are due and SHALL enqueue one background job per due (symbol, kind) pair, plus at most one global-data job per run.

#### Scenario: Coordinator fans out per symbol at the top of the hour
- **WHEN** the clock reaches HH:00 and Sidekiq is running
- **THEN** the coordinator job runs once and enqueues a refresh job for each symbol in the refresh universe that has at least one due data kind

#### Scenario: No runs on weekends
- **WHEN** it is Saturday or Sunday in US Eastern time
- **THEN** the coordinator job is not enqueued

#### Scenario: Schedule follows Eastern time across DST
- **WHEN** US Eastern time switches between EST and EDT
- **THEN** the coordinator still runs at minute 0 of each Eastern-time hour on weekdays

#### Scenario: Only one coordinator run per tick
- **WHEN** the hourly schedule fires
- **THEN** exactly one coordinator job is enqueued for that tick, regardless of how many Sidekiq processes are running

#### Scenario: Nothing due enqueues nothing
- **WHEN** the coordinator runs and every data kind for a symbol is still within its freshness window
- **THEN** no job is enqueued for that symbol

### Requirement: Data kinds refresh on their own cadence
The system SHALL treat each cached data kind as due according to its age in the cache:
- quotes: 55 minutes or older while the US market is open, or older than the most recent 16:00 ET close while it is closed
- daily history: the 1-year candle entry predates the most recent close
- profile and analyst consensus: older than 7 days
- FMP fundamentals: older than 24 hours, and the symbol is not paywall-tombstoned
- global data (FRED macro, Stooq indices, earnings calendar): older than 24 hours

#### Scenario: Quote due during market hours
- **WHEN** the coordinator runs at 11:00 ET on a weekday and AAPL's cached quote is 65 minutes old
- **THEN** a quote refresh job for AAPL is enqueued

#### Scenario: Quote not re-fetched overnight
- **WHEN** the coordinator runs at 02:00 ET and AAPL's quote was cached after the previous 16:00 ET close
- **THEN** no quote refresh job for AAPL is enqueued

#### Scenario: Paywalled fundamentals skipped
- **WHEN** a symbol has an active FMP paywall tombstone
- **THEN** no fundamentals job is enqueued for it

### Requirement: Refreshed data is written to the cache database
Background refresh jobs SHALL fetch data through the existing provider waterfall and SHALL persist results through the same paths as interactive refreshes (`MarketDataService.store_cache` for quotes, candles, analyst and profile data, and `Providers::CacheStore` for provider caches), so each cache key has exactly one row in `data/cache/market_cache.sqlite3`.

#### Scenario: Quote job updates the database row
- **WHEN** a quote refresh job for MSFT completes successfully
- **THEN** the `cache_entries` row for key `MSFT` holds the new value and a new `cached_at`, and no second row for `MSFT` exists

#### Scenario: Provider failure keeps last good data
- **WHEN** every provider fails for a symbol during a job
- **THEN** the existing cached row is left unchanged and the job is retried according to Sidekiq's retry policy

### Requirement: Ten concurrent workers with protected fast lane
The system SHALL process refresh jobs with a Sidekiq concurrency of 10. Slow, rate-limited jobs (history and fundamentals) SHALL be limited to at most 3 concurrently running jobs so that quote and profile jobs always have worker capacity.

#### Scenario: Ten jobs run at once
- **WHEN** 50 refresh jobs are queued
- **THEN** no more than 10 jobs execute simultaneously

#### Scenario: Slow jobs cannot occupy every worker
- **WHEN** 40 history jobs and 40 quote jobs are queued
- **THEN** at most 3 history jobs run at the same time, and quote jobs continue to be processed

### Requirement: Provider rate limits are respected across workers
The system SHALL enforce each provider's minimum call interval across all concurrent workers, and SHALL enforce daily call budgets for providers with daily caps (Alpha Vantage, FMP, Tiingo). When a provider's daily budget is exhausted, calls to it SHALL be skipped, and the provider waterfall SHALL fall through to the next provider.

#### Scenario: Alpha Vantage daily budget exhausted
- **WHEN** 25 Alpha Vantage calls have been made today and another quote job reaches the Alpha Vantage step
- **THEN** Alpha Vantage is not called and the job tries the next provider in the waterfall

#### Scenario: Polygon interval honoured under parallelism
- **WHEN** three history jobs need Polygon simultaneously
- **THEN** successive Polygon calls are spaced at least the configured throttle interval apart

### Requirement: No duplicate refresh jobs
The system SHALL NOT enqueue a refresh job for a (symbol, kind) pair while a previous job for the same pair is still queued or running. The guard SHALL expire automatically if a worker dies, so a symbol is never blocked permanently.

#### Scenario: Previous hour still running
- **WHEN** the coordinator runs while AAPL's history job from the previous hour is still queued
- **THEN** no new history job for AAPL is enqueued

#### Scenario: Crashed job does not block forever
- **WHEN** a worker process is killed mid-job and the guard's expiry elapses
- **THEN** the next coordinator run can enqueue that (symbol, kind) pair again

### Requirement: Web server serves background-refreshed data without restart
The running web server SHALL incorporate cache rows written by other processes (Sidekiq, scripts) into its in-memory cache within 15 seconds of the next request, without restarting and without making provider calls during page renders.

#### Scenario: New quote visible after a background refresh
- **WHEN** a Sidekiq job writes a new AAPL quote and the user loads `/portfolio` more than 15 seconds later
- **THEN** the page shows the new AAPL price

#### Scenario: Render stays cache-only
- **WHEN** `/portfolio` renders after a background sync
- **THEN** no provider HTTP request is made during the render

### Requirement: Background refresh is optional at runtime
The web application SHALL continue to render all pages from cached data when Redis or the Sidekiq process is unavailable.

#### Scenario: Redis stopped
- **WHEN** Redis is not running and the user loads `/dashboard` or `/portfolio`
- **THEN** the page renders successfully from cached data

### Requirement: Start the worker from the Makefile
The system SHALL provide a `make sidekiq` target that starts the Sidekiq process with concurrency 10 and loads the hourly schedule.

#### Scenario: Starting the worker
- **WHEN** the user runs `make sidekiq` with Redis running
- **THEN** a Sidekiq process starts with 10 worker threads, and the weekday hourly refresh and the price-alert check appear on the Cron tab
