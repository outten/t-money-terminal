---
description: Review current changes like a senior engineer
---

Review the current git diff (or the PR if a URL is given) against REVIEW.md. Check logic errors, edge cases, security (secrets, injection), performance, the cache-only render contract, concurrency (Sidekiq threads, `CACHE_LOCK`, shared SQLite), test coverage, and doc updates.

For each issue: severity (Critical / Suggestion / Nitpick), file:line, what's wrong, how to fix. If the code is good, say so briefly. Do not modify files.
