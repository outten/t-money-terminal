# CLAUDE.md

@AGENTS.md

## Project Overview

A self-hosted, open-source investment terminal inspired by the Bloomberg Terminal. The application helps the user understand and keep track of its assets, in particular those that are for retiement.

## Verification
After making changes, ALWAYS verify before calling work done:
1. `make test` (RSpec; must be 0 failures)
2. If you touched `valuate_position` / `annotate_portfolio_signals!` / portfolio rendering: `bundle exec rspec spec/portfolio_perf_spec.rb` (cache-only render contract)
3. If UI/routes changed: `make run` and curl the route on http://localhost:4567

Never commit, push, or open a PR without explicit go-ahead. Update touched docs (README, TODO, AGENTS, ...) in the same change.

## Known Gotchas

Tell me about the mistake and ask me what to do.

## Task Notes
See `notes/` directory for per-task context files. Read the relevant note before starting work on that area.

## Review Standards
See REVIEW.md for the review checklist to satisfy before opening a PR.
