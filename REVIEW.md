# REVIEW.md

Checklist for reviewing a change (human or agent) before it merges.

## Must hold
- `make test` is green (0 failures); new behaviour has specs.
- **Cache-only render contract**: `/portfolio` and `/api/portfolio` never call providers. If `valuate_position`, `annotate_portfolio_signals!` or portfolio rendering changed, `spec/portfolio_perf_spec.rb` passes.
- Docs touched by the change are updated in the same PR (README, AGENTS, TODO, Instructions, CREDENTIALS, test counts).
- No secrets committed: `.credentials` / `.env` stay git-ignored; no keys in code, specs, logs or docs.
- Store writes stay atomic (`MUTEX.synchronize` + write `.tmp` then rename).

## Architecture rules
- Symbol sets come from `RefreshUniverse`; don't build ad-hoc lists.
- Per-symbol refresh logic lives in `RefreshTasks`; Sidekiq jobs and `scripts/scheduler.rb` both call it.
- Provider calls go through the waterfall; rate-capped providers respect `ProviderBudget`.
- In-memory cache mutation in `MarketDataService` happens under `CACHE_LOCK`.
- Snapshots from `ImportSnapshotStore` are frozen and shared: `dup` before mutating.
- Sidekiq Web has no auth: Puma must stay bound to 127.0.0.1.
- Specs never touch the real cache or need Redis (inject fakes, `Sidekiq::Testing.fake!`).

## Common rejections
- Network calls added to a page render path.
- Skipped or deleted failing tests instead of fixing the cause.
- Behaviour change with no doc update.
- Real provider calls in specs.
- `#` comments in `.rerun` (it is shell-split verbatim).
