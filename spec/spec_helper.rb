# Loaded before every spec file via .rspec (`--require spec_helper`).
#
# Pin the test env BEFORE any app file is required. Several specs set this
# themselves, but not all do, and `make test` doesn't export it — so whether
# MarketDataService booted against the dev's real cache used to depend on
# spec load order. Test-env gating (no disk cache reads/writes, no real
# SQLite cache unless MARKET_CACHE_DB points at a temp file) relies on it.
ENV['RACK_ENV'] = 'test'
ENV.delete('MARKET_CACHE_DB')
