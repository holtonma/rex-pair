# rex-pair: guidelines for working in this repo

rex-pair runs Claude Code in one Rex pane and a read-only reviewer agent (Codex, Claude or
agy, Google's Antigravity CLI) in another. A fail-closed ExitPlanMode hook only lets a plan through once the reviewer
says `VERDICT: SHIP` for that plan's exact SHA-256. This repo is **public**: every pushed commit
is published.

## Commands

- `make deps`: fetch pinned bats into `.deps/` (once).
- `make hooks`: turn on the pre-commit hook (lint + unit tests), once per clone.
- `make check`: lint plus all tests. It must pass before every commit and PR.
- `make test-unit` / `make test-integration` / `make lint`.
- `make smoke REVIEWER=codex|claude|agy`: a live round against a real CLI. Not in CI, so run
  it after touching an adapter.
- In a sandbox that can write only to `$TMPDIR` (the Codex reviewer's scratch folder), run the
  suite from there, not with `make -C`: `cd "$TMPDIR" && <repo>/scripts/lint &&
  <repo>/.deps/bats-core/bin/bats -r <repo>/test`. Tests that need `ps` skip there.

## Code rules

- **Bash 3.2 compatible.** macOS ships 3.2 and CI tests on it. Don't use associative arrays,
  `mapfile`/`readarray`, `${x,,}`/`${x^^}`, namerefs (`local -n`), `|&`, `;&`, or negative
  array indices. Use `#!/bin/bash`. The hook shim is POSIX `sh`.
- `set -u` everywhere. Quote every expansion. Never use `eval`. Never build a command line by
  pasting strings together; use arrays (`"${argv[@]}"`).
- Plan text, review text and paths are **data**. They never reach a shell unquoted, and never go
  into JSON except through `jq --arg` / `--argjson`.
- Every file the gate or the waiter reads (`status.json`, `run.json`, `current`, `review.md`) is
  written through `publish` (temp file + `mv`), so a reader never sees half a file.
- **The gate fails closed.** Missing, unreadable, running or failed state blocks ExitPlanMode.
  Any change that could let it open in a new case needs a test proving it's intended.
- Locks: acquire with an atomic `ln -s $$`, release only your own, and never reclaim a lock
  automatically (see the comments in `proc.sh`).
- Reviewer-specific code lives only in `lib/rex-pair/reviewers/<name>.sh`, behind the adapter
  contract. A reviewer must run read-only, and the adapter must pass the CLI's read-only
  flags; contract tests check this.
- The reviewer process runs without `REX_PAIR` / `CODEX_REVIEW` in its environment.
- Messages to users are short, plain sentences that say what to do next.
- No personal paths (`/Users/<name>`), hostnames or secrets in any file. `make lint` checks this.

## Tests

- Every behavior change comes with a bats test, and every bug fix with a regression test that
  fails without the fix.
- Tests never touch the real `$HOME`: use `use_temp_home` from `test/helpers.bash`.
- Tests never call real agent CLIs or a real Rex server. Use the mocks in `test/fixtures/bin/`,
  driven by `MOCK_*` env vars, which record their argv.
- Concurrency and crash tests must be deterministic: use the `REX_PAIR_TEST_PAUSE` hook
  points, not sleeps and luck.

## Workflow

- Never commit to `main`. Use a branch and a PR, with CI green before merge.
- Commits are small and focused, with a message that says why.
- Plans go through the reviewer loop (this tool, dogfooded). Never edit a plan after SHIP. After
  implementing, run the `--diff` audit and fix valid findings before calling the work done.
- Update `CHANGELOG.md` (Unreleased) for any change a user would notice.
