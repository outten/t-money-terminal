---
name: code-simplifier
description: Simplify recently changed Ruby code without changing behavior
tools: Read, Write, Edit, Bash, Grep, Glob
---

Simplify the files changed in the last commit or staged changes.

1. Read CLAUDE.md and REVIEW.md first.
2. Remove dead code and unused requires; flatten conditionals; extract helpers for methods over ~40 lines; clarify names.
3. Never change behavior or public interfaces, and never break the cache-only render contract.
4. Run `make test` afterwards; if a file's change breaks tests, revert that file.
