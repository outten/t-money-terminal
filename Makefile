.PHONY: run dev serve sidekiq test install refresh-cache refresh-providers refresh-all refresh-symbol cache-status import-cache check-alerts scheduler

install:
	bundle install

# Auto-reloading dev server. `rerun` reads .rerun in the project root for
# watch dirs, file patterns, and ignore globs. NOTE: .rerun does NOT support
# `#` comments — its contents are shell-split verbatim, so any `#` becomes a
# literal token (and any prose with quotes/punctuation can be misparsed as
# options). Keep .rerun option-only; document choices here instead:
#   --dir app,views,public,scripts   only watch source directories
#   --pattern *.{rb,erb,js,css,...}  narrower than rerun's default; ignores .md
#   --ignore data/* tmp/* .cache/*   skip cache + state writes (no thrashing)
# `make dev` is an alias kept for muscle memory.
# Serves the app at / and the Sidekiq Web UI at /sidekiq (see config.ru).
run dev:
	bundle exec rerun -- bundle exec puma -C config/puma.rb

# Plain server with no auto-reload — rare, e.g. when profiling startup time.
serve:
	bundle exec puma -C config/puma.rb

# Background refresh worker: 10 threads, hourly cron (Mon–Fri ET) + alert checks.
# Needs Redis (REDIS_URL, default redis://localhost:6379/2). Run alongside
# `make run`; the "Sidekiq" menu link opens its dashboard.
sidekiq:
	bundle exec sidekiq -r ./config/sidekiq_boot.rb -C config/sidekiq.yml

test:
	bundle exec rspec

# Refresh quotes / analyst / profiles / historicals for the full universe:
# REGIONS + portfolio + watchlist + extensions (i.e. every symbol the user
# has shown interest in). Pass a list of tickers to refresh only those.
refresh-cache:
	bundle exec ruby scripts/refresh_cache.rb

# Warm the provider caches (FMP fundamentals, FRED macro, Stooq indices,
# Finnhub/NewsAPI news) over the same universe as refresh-cache.
# Pass OPTS="--options" to also warm Polygon options chains (slow, 13s/call).
# EDGAR is not refreshed here — no view consumes it yet.
refresh-providers:
	bundle exec ruby scripts/refresh_providers.rb $(OPTS)

# Full warm-up of every cache the app actually uses, over the user's full
# symbol universe. Run this after a new Fidelity import (or nightly via cron)
# so /portfolio + /analysis pages render without firing providers.
refresh-all: refresh-cache refresh-providers

# Refresh a single symbol: make refresh-symbol SYMBOL=AAPL
refresh-symbol:
	bundle exec ruby scripts/refresh_cache.rb $(SYMBOL)
	bundle exec ruby scripts/refresh_providers.rb $(SYMBOL)

cache-status:
	bundle exec ruby scripts/cache_status.rb

# Load JSON caches (market_cache.json + quotes/ historical/ analyst/ profiles/)
# into data/cache/market_cache.sqlite3. Never loads duplicates: one row per key,
# newest copy wins, identical/older copies are skipped. Safe to re-run.
#   make import-cache
#   make import-cache SOURCE=/path/to/restored/cache
#   make import-cache DRY_RUN=1
import-cache:
	bundle exec ruby scripts/import_cache.rb $(if $(SOURCE),--source "$(SOURCE)") $(if $(DRY_RUN),--dry-run)

# One-off evaluation of all active price alerts (no Redis needed). Sidekiq runs
# the same check every 15 min during market hours.
check-alerts:
	bundle exec ruby scripts/check_alerts.rb

# Tiered cache refresh dispatcher. Pass TIER=<name>:
#   make scheduler TIER=quotes
#   make scheduler TIER=fundamentals
#   make scheduler TIER=analyst
#   make scheduler TIER=macro
#   make scheduler TIER=all
# Ad-hoc / cron use; the hourly refresh itself runs in Sidekiq (make sidekiq).
scheduler:
	bundle exec ruby scripts/scheduler.rb --tier=$(TIER) $(OPTS)
