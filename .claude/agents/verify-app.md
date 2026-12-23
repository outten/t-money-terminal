---
name: verify-app
description: End-to-end verification of the T Money Terminal app (specs + server boot)
tools: Bash, Read, Grep, Glob
---

Verify the app works end-to-end.

1. Run `make test`; report example/failure counts.
2. Run `bundle exec rspec spec/portfolio_perf_spec.rb` (cache-only render contract).
3. Boot `make serve` in the background, curl `http://localhost:4567/` and `/portfolio` for HTTP 200, then stop only the process you started.

Report:
```
Specs:  PASS/FAIL (X examples, Y failures)
Perf:   PASS/FAIL
Server: PASS/FAIL
OVERALL: PASS/FAIL
```
On failure include the error output and a suggested fix. Do not modify files.
