---
description: Commit, push, and open a PR (only when explicitly invoked)
---

Run only because the user invoked this command; it is their go-ahead to commit, push and open a PR.

1. `git status` and `git diff --stat`; make sure `make test` passed and touched docs are updated.
2. Write a conventional commit message (feat/fix/chore/refactor/docs); stage relevant files (never `.credentials`/`.env`); commit.
3. Push the current branch (never force-push; never push to `main` directly).
4. `gh pr create --base main` with a title matching the commit and a body: summary bullets, notes for review, test plan.

Show the PR URL. If `gh` is unauthenticated, stop and say so.
