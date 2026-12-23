---
description: Guided feature development from spec to PR
---

Build a feature step by step:

1. Ask what to build (requirements, constraints, edge cases).
2. Write a short spec, then a plan (files to create/modify, architecture choices) and get my approval before coding.
3. Implement in small steps, with specs. Respect REVIEW.md (cache-only renders, `RefreshUniverse`, `ProviderBudget`).
4. Run `make test` (and `spec/portfolio_perf_spec.rb` if portfolio rendering changed); update touched docs.
5. Ask whether to commit and open a PR; never do so without my go-ahead.
