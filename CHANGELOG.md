# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- One reviewer order. `REX_PAIR_REVIEWERS=agy,codex,agy-claude,claude` (also the built-in
  default), `open --reviewers LIST`, `"reviewers"` in `~/.config/rex-pair/config.json`, or
  `lanes.reviewers` in a lane's settings. Every round and audit runs on the first reviewer in
  it that can run now, whatever the review used before. `--reviewer`, `--fallback`,
  `REX_PAIR_REVIEWER`, `REX_PAIR_FALLBACK`, `lanes.reviewer` and `lanes.fallback` still work:
  this one, then those. ([#53](https://github.com/holtonma/rex-pair/issues/53))
- Usage limits are remembered for all your sessions, in `~/.local/state/rex-pair/limits/`:
  until the reset the reviewer named, or for an hour. When every reviewer that can run is at
  its limit, the round waits for the first reset, however long, and starts by itself; `wait`,
  `status` and the status line say so. ([#53](https://github.com/holtonma/rex-pair/issues/53))
- `rex-pair reviewers` prints the order and who can run now; `doctor` and `open` report the
  same. ([#53](https://github.com/holtonma/rex-pair/issues/53))
- A reviewer that isn't signed in is skipped, with the command that signs in. One that stops at
  a sign-in prompt is ended within seconds instead of at the time limit, and the round goes on
  with the next. ([#50](https://github.com/holtonma/rex-pair/issues/50))
- A reviewer that fails a round by itself (it crashed, timed out, or left no review) is
  skipped by every session for an hour, and the round runs again on the next reviewer. A review
  without a verdict still just fails. `rex-pair reviewers` shows the reason.
  ([#53](https://github.com/holtonma/rex-pair/issues/53))
- Release-train lanes: `rex-pair open --greenlight --lane N` starts a greenlight session that
  keeps taking items in one repo, with its reviewer and fallback from `lanes` in the repo's
  `.hopper/conductor.json` and a session named `lane-<repo>-<n>`. After each item Claude runs
  `rex-pair handoff` in the review pane, which waits for Claude's pane to be idle and for
  `hopper lane next` to have an item, then sends `/clear` and the lane prompt. The rule
  covers ready checks, PR items (car briefs, major bumps park), train bumps and reverts. ([#42](https://github.com/holtonma/rex-pair/issues/42))
- An `agy-claude` reviewer: agy on a Claude model (`REX_PAIR_AGY_CLAUDE_MODEL`, default
  `claude-opus-5-5-medium`), which uses agy's separate Claude quota. With
  `REX_PAIR_REVIEWER=agy REX_PAIR_FALLBACK=agy-claude,codex,claude`, a review that hits agy's
  Gemini limit goes on with agy on Claude before leaving agy. It runs with the same read-only
  settings and checks as `agy`. ([#41](https://github.com/holtonma/rex-pair/issues/41))

### Changed
- A review no longer keeps its reviewer: the order decides for each round. `review --reviewer
  NAME` tries NAME first for that round only. Coming back to a reviewer starts a fresh session
  that reads the earlier reviews. ([#53](https://github.com/holtonma/rex-pair/issues/53))
- `open` skips a reviewer that can't run here, and says so, instead of refusing; it refuses when
  none can, or when the one named with `--reviewer` can't. With only a reviewer set, the rest
  of the default order follows it (`--fallback none` for no others). `--fallback` no longer
  needs `--greenlight`. ([#53](https://github.com/holtonma/rex-pair/issues/53))
- Gone: `fallback: none left` and `limit: no wait`, the 3-wait and 12-hour caps, and
  `REX_PAIR_LANE_MAX_WAIT`. ([#53](https://github.com/holtonma/rex-pair/issues/53))
- The agy reviewers check their model against `agy models`: `doctor` warns, `open` refuses,
  and a fallback chain skips a reviewer whose model agy doesn't list. If agy can't list its
  models, or takes more than 10 seconds, the check doesn't refuse.
- The `agy` reviewer now reviews a repo that keeps only agent skills in `.agents/skills`
  (`SKILL.md` and `.md`/`.txt` reference files, as openspec does). Anything else in an agy
  config folder still refuses, and the message now names the file: an `mcp_config.json`
  at any depth, other config, hooks, plugins, rules, scripts, executables, symlinks, or a
  folder that can't be fully read. ([#38](https://github.com/holtonma/rex-pair/issues/38))

### Fixed
- The agy reviewers work in a `git worktree`: agy is given read access to the shared git folder
  outside the repo, which it couldn't ask for headless, so every round ended with no output.
  ([#46](https://github.com/holtonma/rex-pair/issues/46))
- `open` with a folder that doesn't exist names that folder, not `.`.
  ([#46](https://github.com/holtonma/rex-pair/issues/46))

## [0.2.0] - 2026-12-06

### Added
- A fallback chain: `REX_PAIR_FALLBACK` (and `open --greenlight --fallback`) take an ordered
  list, like `codex,claude`. A round that hits a usage limit is rerun on the first reviewer
  in the list that the review hasn't used and that can run, then the next, and so on.
  Progress is kept in the review's own switch history, so a later round or audit never goes
  back to a reviewer it used. `wait` follows every hop and prints `fallback: none left (...)`
  when the list runs out; the greenlight rule acts on that line. The README shows how to set
  your reviewer order once in `~/.zshrc`. ([#32](https://github.com/holtonma/rex-pair/issues/32))
- The `agy` reviewer: Google's Antigravity CLI, signed in with your Google account
  (`--reviewer agy`, `REX_PAIR_REVIEWER=agy`). It runs headless with deny rules, for that run
  only, on every action but reading, which win over your own agy settings. It refuses a repo
  with its own agy config (`.agents/` and similar), because agy would start an MCP server
  listed there, and refuses while your own agy config has MCP servers, hooks or plugins.
  It can't run tests. ([#31](https://github.com/holtonma/rex-pair/issues/31))
- Model and effort for every reviewer: `REX_PAIR_AGY_MODEL`, `REX_PAIR_CODEX_MODEL`,
  `REX_PAIR_CLAUDE_MODEL`, and `REX_PAIR_<REVIEWER>_EFFORT` (`low` to `max`). They are
  checked before a round starts, `open` passes them on to the review pane, and each round's
  status and `rex-pair summary` record the model and effort it used.
  ([#31](https://github.com/holtonma/rex-pair/issues/31))
- `rex-pair summary [--run RUN] [--json] -- PLAN`: a review's history as Markdown, ready for a
  PR description: the base commit, the reviewer and any switch, each round and audit with its
  result and finding count, and each finding's headline (printed only as inline code, since
  it is review text). Greenlight PRs use it for their review history. Both rubrics now ask
  for a `1. **High — headline**` line per finding, and for earlier findings as
  `- Earlier N:` lines. ([#12](https://github.com/holtonma/rex-pair/issues/12))
- `rex-pair open` gives the review pane a chip in Rex named after its reviewer (Rex's program
  status `app=`), matching the ✳ claude chip Claude Code puts on its own pane. A greenlight
  fallback moves the chip to the new reviewer. `REX_PAIR_PROGRAM_STATUS=never` turns it off,
  and `open` now passes that setting on to the review pane.
  ([#14](https://github.com/holtonma/rex-pair/issues/14))
- `rex-pair review --run RUN --reviewer NAME`: switch a review to another reviewer from the
  next round or audit on, keeping its ID, numbering and history; the new reviewer starts a
  fresh session and reads the earlier reviews. `REX_PAIR_REVIEWER` that disagrees with a
  review's reviewer is no longer ignored silently. With `REX_PAIR_FALLBACK` set, a round that
  fails on a usage limit is rerun on that reviewer in the same review, and `wait` follows it.
  `wait`, `status` and the banner name each round's reviewer. Greenlight switches the same
  review instead of starting a new one. ([#28](https://github.com/holtonma/rex-pair/issues/28))
- `rex-pair open --name NAME`: labels the Rex session and names Claude's session after the
  task (e.g. `golfmajors-siteindexing`), so sessions on one repo are easy to tell apart.
  ([#24](https://github.com/holtonma/rex-pair/issues/24))
- Greenlight mode: `rex-pair open --greenlight [--fallback NAME|none] [--max N]` runs a
  session unattended. Claude takes recommended paths, switches reviewer on a usage limit,
  implements right after SHIP, audits, and opens PRs with your verification steps, then
  takes the next queued issue. It never merges, releases or touches secrets. The gate needs
  SHIP in greenlight, and a new `PermissionRequest` hook (added by `rex-pair install`)
  approves the plan only on SHIP. ([#22](https://github.com/holtonma/rex-pair/issues/22))
- `rex-pair status [--json] [--limit N] [-- PLAN]`: one line per plan's current review:
  the latest round or audit, its verdict or how long it has been running, and the gate's
  own decision. A failed or timed-out round shows as such, even if it printed a verdict.
  Read-only. ([#11](https://github.com/holtonma/rex-pair/issues/11))
- The review pane shows a header when a round starts (round or audit, reviewer, plan, run)
  and a banner when it ends: SHIP, HOLD with its number of findings, or FAILED, TIMEOUT
  or INVALID with the error. Colors only on a terminal; `REX_PAIR_COLOR` and `NO_COLOR`
  control them. ([#13](https://github.com/holtonma/rex-pair/issues/13))
- `REX_PAIR_NOTIFY=on|desktop|bell`: a desktop notification (macOS or `notify-send`)
  and/or a terminal bell when a round or audit finishes, e.g. `round 2 HOLD (3 findings)`.
  Off by default; `rex-pair open` passes it on to the review pane.
  ([#10](https://github.com/holtonma/rex-pair/issues/10))
- `rex-pair statusline`: one line for Claude Code's status line about this session's
  review (round, verdict, findings, gate). Silent when there's none; its cost doesn't grow
  with the review history. In Rex, the review pane also reports working, done or error
  through Rex's program status (OSC 7501); `REX_PAIR_PROGRAM_STATUS` controls it.
  ([#20](https://github.com/holtonma/rex-pair/issues/20))

### Removed
- The experimental `gemini` reviewer and `REX_PAIR_ALLOW_UNSANDBOXED`. Gemini CLI now refuses
  personal Google sign-ins and points to Antigravity, so `agy` replaces it.
  ([#15](https://github.com/holtonma/rex-pair/issues/15))

### Changed
- `open --greenlight` without `--fallback` now uses `REX_PAIR_FALLBACK` from the environment,
  checked, before its default. `open` always passes the fallback it resolved to the review
  pane, `none` included. ([#32](https://github.com/holtonma/rex-pair/issues/32))
- The finding count in the banner, the notification and the status line now also counts
  findings written as `**1. Low: …`, `1. **Low, file:** …` and `**High (…) — …`, which
  showed as 0 findings before. Lines that start with a severity and a number (`**Low 1:`)
  are not counted, so a round's list of earlier findings isn't counted as new ones.
- `rex-pair open` no longer labels Claude's pane `claude`: Claude Code's own chip names it,
  and the label only duplicated it. ([#14](https://github.com/holtonma/rex-pair/issues/14))
- Nothing from a reviewer or a file reaches the terminal raw: the live view, the startup
  line, the banner and `rex-pair:` error messages drop control characters (escape codes,
  carriage returns), keeping line breaks.

## [0.1.0] - 2026-12-04

The first release. rex-pair grew out of `codex-review` v5, the script from the
[blog post](https://holtonma.github.io/posts/exploring-rex-part-1-addressable-panes/).

### Highlights
- `rex-pair open [REPO] [--reviewer NAME] [-- CLAUDE-ARGS]` opens a Rex session: Claude Code
  on the left, a read-only reviewer on the right.
- **A fail-closed `ExitPlanMode` gate.** It opens for a plan's exact text (its SHA-256)
  on:
  - `VERDICT: SHIP`;
  - 4 completed rounds in the review, the last on the current text;
  - your `skip`.

  No review, or a running, failed or out-of-date round, blocks it.
- **Three reviewers:** Codex (default), Claude, and Gemini (experimental).
- **Diff audits:** after implementing, the reviewer audits the changes against the
  approved plan.
- `doctor` checks the install and says how to fix each problem.
- `install.sh` installs and uninstalls cleanly. Uninstall restores your exact
  `settings.json` and `CLAUDE.md`.

### Commands
- `review --start | --run | --diff [--base REF]` runs a plan round or a diff audit. Audits
  cover committed and uncommitted changes since the review started, or since `REF`.
- `wait --run RUN (--round N | --audit N)` waits for that exact round. It prints its
  outcome, verdict and files, and returns early if the round failed to start or its runner
  died.
- `next --run RUN (--round | --audit)` prints the number the next round or audit will get.
- `check [--dry-run]` shows the gate's decision. `--dry-run` also shows whether an edited
  plan would lock again (it exits 3 if it wouldn't), without changing anything.
- `skip` lets a plan through for its exact text, also before any review.
- `stop [--force]` cleans up after a crash. Plain `stop` refuses to end a review that is
  still running.
- `dir` prints a plan's review folder. `install [--dry-run]`, `uninstall`.
- `./install.sh [--prefix DIR] [--migrate-legacy-zsh] [--uninstall]` copies rex-pair to
  `~/.local/lib/rex-pair` and links `~/.local/bin/rex-pair`.

### Reviewers
- **codex:** Codex's OS sandbox in `workspace-write`. The only place it can write is a
  scratch folder made for each round under TMPDIR, so it can run the tests. The folder is
  deleted after the round, and `stop` retries if that fails. `writable_roots` is always set
  on the command line, so your Codex config can't add folders. It resumes its session
  between rounds.
- **claude:** Claude Code with only Read, Grep and Glob, `dontAsk`, `--restricted` and no
  MCP. It can't run tests. It resumes its session.
- **gemini** (experimental, refused unless `REX_PAIR_ALLOW_UNSANDBOXED=1`): an admin
  policy that allows only file-reading tools, a clean Gemini home and an untrusted repo.
  It needs `GEMINI_API_KEY` or Vertex AI.
- Each prompt ends with what the reviewer's tools can do, and when a reviewer fails (a
  usage limit, say), the gate and `wait` show its own error.
- `make smoke REVIEWER=…` runs a live round whose plan tells the reviewer to write files.
  It passes only if the repo is untouched.

### Safety
- Plan and review text are data: never evaluated, never pasted into a command line.
- Locks are an atomic `ln -s` that names its owner. Only the owner releases one, and a
  stale lock is never reclaimed automatically: `stop` clears it.
- Processes are identified by pid plus start time, so a reused pid is never waited on or
  signalled.
- When the gate blocks, the `skip` command is shown to you only, as a hook
  `systemMessage`. The reason Claude sees doesn't mention it.
- Reviewers run without `REX_PAIR`, `CODEX_REVIEW`, or Rex's variables (`REX_SERVER`,
  `REX_BLOCK`, `REX_SESSION`, `REX_PAIR_SESSION`, `REX_PAIR_PANE`).
- See [SECURITY.md](SECURITY.md) for the threat model.

### Coming from codex-review v5
- New names: `REX_PAIR*` variables, `~/.claude/plans/rex-pair-reviews/`, hook
  `rex-pair-gate.sh`, and its own CLAUDE.md block. It installs alongside v5, and the two
  never share state.
- `./install.sh --migrate-legacy-zsh` removes v5's `rex-pair` zsh function, with a backup.
- Install no longer edits `~/.zshrc` or writes a rubric to `~/.claude`. The rubric ships in
  `share/rex-pair/`, and `REX_PAIR_RUBRIC` overrides it.
- Install writes through symlinked `settings.json`, `CLAUDE.md` and `~/.zshrc` (dotfile
  repos) instead of replacing the link with a file.
- Messages give runnable commands, with rex-pair's full path and the plan path quoted.
- Fixed from v5:
  - pid reuse;
  - the lock race;
  - `stop` now also ends a stuck diff audit;
  - a failed round no longer leaves `review.md.tmp` behind;
  - the live review view no longer stops at a non-JSON line;
  - help text no longer depends on the script's own line numbers.

[Unreleased]: https://github.com/holtonma/rex-pair/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/holtonma/rex-pair/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/holtonma/rex-pair/releases/tag/v0.1.0
