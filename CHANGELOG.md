# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- The Codex reviewer can run the tests: each round gets a scratch folder under TMPDIR, its
  only writable place, which is deleted after the round (`rex-pair stop` retries if that
  fails). Codex now runs in `workspace-write` with that folder as its only writable root.
- Tests that need `ps` skip where it is blocked (as in Codex's sandbox), but never in CI.

### Changed
- Reviewers no longer inherit Rex's variables (`REX_SERVER`, `REX_BLOCK`, `REX_SESSION`,
  `REX_PAIR_SESSION`, `REX_PAIR_PANE`).
- Requirements: macOS only, since Rex is macOS-only.
- `rex-pair check --dry-run -- PLAN`: the gate's decision as the plan is, and as if it had
  been edited, without changing anything. It exits 3 if an edited plan would get through.
- `rex-pair skip` works before any review was started, for the plan's exact text, until a
  review starts. Before, the first block a user hit ("no review yet") offered a `skip`
  that refused.
- When the gate blocks, the `skip` command is shown to the user only (a hook
  `systemMessage`); the reason Claude sees no longer mentions it.
- Project scaffolding: MIT license, lint (shellcheck, shfmt, home-path and secret checks),
  pinned bats test setup, pre-commit hook, CI on macOS (bash 3.2) and Linux.
- The original `codex-review` v5 imported unchanged as `legacy/codex-review`, with
  characterization tests that pin its behavior: the full ExitPlanMode gate matrix, review
  rounds and session resume, verdict parsing, timeouts and process-group cleanup, crash
  recovery and `--stop`, locks, diff audits, input validation, and install/uninstall. A mock
  Codex CLI (`test/fixtures/bin/codex`) drives them without network or credentials.
- `rex-pair`: v5 restructured into `bin/` + `lib/rex-pair/` + `share/rex-pair/`, with
  subcommands (`review`, `check`, `check-hook`, `skip`, `stop`, `dir`, `install`,
  `uninstall`) and a reviewer adapter interface (`lib/rex-pair/reviewers/`; Codex first).
- `review --diff --base REF`; a review records its base commit at `--start`, and audits cover
  committed and uncommitted changes since then.
- `install --dry-run`; uninstall restores your exact `settings.json` and `CLAUDE.md` bytes,
  and removes a `settings.json` that install created.
- Claude as a reviewer (`REX_PAIR_REVIEWER=claude`): headless, read-only (`--tools
  Read,Grep,Glob`, `dontAsk`, `--restricted`, no MCP), session resume. See SECURITY.md.
- The reviewer's own error (a usage limit, say) is recorded in the status `error` field and
  shown by the gate. Before, it could be lost in the events log with an empty stderr.
- `stop --force` ends a review that is still running; plain `stop` refuses to.
- Each prompt ends with what the reviewer's tools can do (Codex can run the tests; Claude
  can't, and is told not to claim test results).
- `rex-pair open [REPO] [--reviewer NAME] [-- CLAUDE-ARGS]`: the two-pane Rex launcher, as a
  command instead of a zsh function. Both panes start without codex-review (v5) variables;
  only Claude's pane gets `REX_PAIR=1`.
- `rex-pair wait --run RUN (--round N | --audit N)`: waits for that exact round, prints its
  outcome, verdict and files, and returns early if the round failed to start or its runner
  died. With `rex-pair next`, which prints the number the next round or audit will get, the
  CLAUDE.md rule uses it instead of a hand-written polling loop.
- `rex-pair doctor`: checks tools, reviewers, the hook, the rule and the old zsh function, and
  says how to fix each problem.
- `./install.sh [--prefix DIR] [--migrate-legacy-zsh] [--uninstall]`: installs a copy to
  `~/.local/lib/rex-pair` and links `~/.local/bin/rex-pair`.
- `install --migrate-legacy-zsh` removes only v5's `rex-pair` zsh function (with a backup).
- A user README: install, use, reviewers, configuration, migrating, uninstall.
- `make smoke REVIEWER=codex|claude|gemini`: a live round whose plan tells the reviewer to write
  files; it passes only if the repo is untouched. `gemini` is skipped without `GEMINI_API_KEY`.
- Gemini CLI as a reviewer (`REX_PAIR_REVIEWER=gemini`), **experimental**: refused unless
  `REX_PAIR_ALLOW_UNSANDBOXED=1` until a live smoke run passes.
  - Read-only by an admin policy that allows only file-reading tools, a clean Gemini home,
    and an untrusted workspace; see SECURITY.md.
  - Needs `GEMINI_API_KEY` or Vertex AI env vars: Google sign-in no longer works for Gemini
    CLI.
- The live review view keeps going past a non-JSON line on the reviewer's stdout; before, one
  such line ended it.

### Changed (from codex-review v5)
- Names: `REX_PAIR*` variables, `~/.claude/plans/rex-pair-reviews/`, hook
  `rex-pair-gate.sh`, and its own CLAUDE.md block, so it installs alongside v5.
- The reviewer runs without `REX_PAIR` / `CODEX_REVIEW` in its environment.
- Install no longer edits `~/.zshrc` or writes a rubric to `~/.claude` (the rubric ships in
  `share/rex-pair/`; `REX_PAIR_RUBRIC` overrides it).
- Install writes through symlinked `settings.json`, `CLAUDE.md` and `~/.zshrc` (dotfile repos)
  instead of replacing the link with a file.
- Messages give runnable commands with rex-pair's full path and the plan path quoted.

### Fixed (from codex-review v5)
- Pid reuse: locks and status files record process identity (pid + start time, read the
  same way whatever the caller's TZ or locale), so a stale pid that now belongs to another
  process is neither waited on nor signalled. A reviewer group from before the last boot is
  never signalled, and an unreadable start time counts as alive.
- Lock race: the lock is now an atomic `ln -s` that names its owner, is released only by its
  owner, and is never reclaimed automatically. A stale lock fails closed until `stop`.
- `stop` also ends a stuck diff audit.
- A failed round no longer leaves `review.md.tmp` behind.
- Help text no longer depends on the script's own line numbers.
