# rex-pair

**A second agent reviews Claude Code's plan before Claude is allowed to act on it.**

![A Rex window with two panes. On the left, Claude Code is writing code. On the right, the reviewer's notes on the plan end with "No new issues found" and "VERDICT: SHIP".](docs/images/agent-and-reviewer.png)

*Claude Code on the left, the reviewer on the right. The plan got its SHIP in round 3, so Claude is now writing the code.*

rex-pair opens a [Rex](https://www.superlogical.com/rex) session with two panes: Claude Code on
the left, a read-only reviewer (Codex, Claude, or Google's Antigravity CLI, `agy`) on the right. When Claude finishes a plan, it
sends it to the reviewer and revises until the reviewer says `VERDICT: SHIP`. A hook blocks
`ExitPlanMode` until then, for that exact plan text (or until 4 rounds are done, or you
`skip`). After implementing, Claude has the reviewer audit the diff too.

The background story: [Exploring Rex (Part 1): addressable panes](https://holtonma.github.io/posts/exploring-rex-part-1-addressable-panes/).

## How it works

```
 Claude Code (left)                          Reviewer (right, read-only)
 ──────────────────                          ───────────────────────────
 writes a plan in plan mode
 rex send → "rex-pair review …"  ─────────▶  reads the plan and the repo
                                             writes findings + VERDICT: SHIP | HOLD
 "rex-pair wait" reads it  ◀───────────────  review.md + status.json on disk
 HOLD: fixes the plan, next round
 SHIP: ExitPlanMode is allowed  (hook checks the plan's SHA-256;
       also after 4 rounds, or your skip)
 implements, then "review --diff"  ───────▶  audits the changes against the plan
```

- **Fail-closed gate.** No review, a running or failed round, or a plan edited after SHIP: the
  `ExitPlanMode` hook says no. It opens for the plan's exact current text on SHIP, after 4
  completed rounds in the review (the latest one on that text; revising between rounds
  doesn't reset the count, so a standing disagreement can't block forever), or on your
  `skip`. It only applies to sessions started with `rex-pair open`.
- **Read-only reviewer.** Codex runs in its OS sandbox, writing only to a per-round scratch
  folder for its tests; Claude runs with only Read, Grep and Glob.
- **Everything on disk.** Each round's prompt, review and status is kept under
  `~/.claude/plans/rex-pair-reviews/`.

## Requirements

- macOS or Linux, bash 3.2 or later, and `jq`. On Linux, run it in Rex sessions on that machine,
  and connect to them from the Rex app on a Mac
- [Rex](https://www.superlogical.com/rex) and [Claude Code](https://docs.anthropic.com/en/docs/claude-code)
- At least one reviewer CLI, signed in: [Codex](https://github.com/openai/codex), Claude Code,
  or the [Antigravity CLI](https://antigravity.google/product/antigravity-cli/) (`agy`; run
  `agy login` in a Rex pane to sign in with your Google account)

## Install

```sh
git clone https://github.com/holtonma/rex-pair.git
cd rex-pair
./install.sh
~/.local/bin/rex-pair doctor
```

`install.sh` copies rex-pair to `~/.local/lib/rex-pair`, links `~/.local/bin/rex-pair`, and adds
the hook and the review rule to `~/.claude/settings.json` and `~/.claude/CLAUDE.md` (backups are
saved next to them). Use `--prefix DIR` to install somewhere else. Add `~/.local/bin` to your
`PATH` to type just `rex-pair`; the examples below assume it. `doctor` tells you anything still
missing.

To upgrade, `git pull` and run `./install.sh` again. For a fixed version, check out a
release tag first (`git checkout v0.2.0`); see
[Releases](https://github.com/holtonma/rex-pair/releases).

## Use

```sh
rex-pair open ~/code/my-app                     # the first reviewer that can run reviews
rex-pair open ~/code/my-app --reviewers codex,claude   # Codex, or else Claude
rex-pair open . -- --model opus                 # arguments after -- go to claude
rex-pair open ~/code/my-app --name my-app-login # name the session after the task
```

`--name` labels the Rex session and names Claude's session (`claude --name`), so several
sessions on one repo are easy to tell apart. It takes 1-64 characters from `a-z`, `0-9` and
`-` (uppercase is lowercased); without it, the session is named after the folder.

Then work as usual: ask Claude for a plan (plan mode, Shift+Tab). Before leaving plan mode,
Claude sends the plan to the right pane, waits for the verdict and revises on HOLD, up to 4
rounds. You watch the review happen in the right pane: each round starts with a header
(round, reviewer, plan) and ends with a banner (SHIP, HOLD with its number of findings, or
what went wrong). To hear about it instead of watching, set `REX_PAIR_NOTIFY=on` (a desktop
notification and a terminal bell), for example `REX_PAIR_NOTIFY=on rex-pair open`.
In Rex, the review pane also reports its state (working, done or error)
through Rex's program status, so Rex's chrome shows it. It also shows a chip named after its
reviewer (`codex`, `agy`, or Claude's ✳ claude), next to the ✳ claude chip Claude Code
puts on the left pane. A round sets that chip in whatever Rex pane it runs in, so a
fallback reviewer's run moves it to the new reviewer.

Sessions you start with plain `claude` are not affected.

`rex-pair status` shows what each review is doing: its latest round or audit, the verdict
or how long it has been running, and whether the gate would open now (`--json` for
scripts).

`rex-pair summary -- PLAN.md` prints a review's history as Markdown for a PR description: the
base commit, the reviewer (and any switch), a table of rounds and audits with their results
and finding counts, and each finding's headline. `--run RUN` picks a review other than the
plan's current one, and `--json` prints the data instead. Headlines are review text, so they
are printed only as inline code, where GitHub turns nothing into a mention, a link or markup.

### What Claude does

`install` adds a rule to `~/.claude/CLAUDE.md`. In a `rex-pair open` session it tells Claude
to send the plan to the right pane, wait with `rex-pair wait` (never by polling the pane),
fold in valid findings and note rejected ones with a reason, stop after SHIP or 4 rounds,
and never edit the plan after SHIP. After implementing, Claude runs up to 3 `--diff`
audits. Those are instructions; the hook is the part that's enforced.

When the gate blocks, Claude sees why, but not how to get around it: the `skip` command is
shown to you only, as a hook message. Run it in another terminal, not with `!`, since output
of `!` goes into Claude's context. (That hook message relies on Claude Code behavior that
isn't documented; if your version doesn't show it, the table below still applies.)

### When something goes wrong

| Situation | Command |
|---|---|
| Let a plan through without SHIP (also before any review) | `rex-pair skip -- PLAN.md`, in a terminal |
| A crashed review left a lock or a reviewer behind | `rex-pair stop -- PLAN.md` |
| End a review that is still running | `rex-pair stop --force -- PLAN.md` |
| How do my reviews stand? | `rex-pair status` (or `rex-pair status -- PLAN.md`) |
| The review history, for a PR | `rex-pair summary -- PLAN.md` |
| What would the gate decide? | `rex-pair check -- PLAN.md` |
| ...and does it lock again if the plan is edited? (changes nothing) | `rex-pair check --dry-run -- PLAN.md` |
| Where are this plan's reviews? | `rex-pair dir -- PLAN.md` |

`rex-pair --help` lists every command.

## Greenlight mode

For unattended runs (overnight, several sessions at once), start a session with
`--greenlight`. Claude then works queued [Hopper](https://github.com/holtonma/hopper) issues
end to end and leaves PRs ready for you to verify:

```sh
rex-pair open ~/git/app --greenlight -- "/hopper work o/app#12"
```

What changes, only in that session:

- Where Claude would ask you to pick and has a clear recommendation, it takes it and lists
  it under "Decisions made for you" in the PR.
- Plan review goes up to 8 rounds, and the gate needs the reviewer's SHIP: the 4-round
  escape is off, since nobody is there to approve.
- A `PermissionRequest` hook approves EnterPlanMode, and ExitPlanMode only on SHIP for the
  plan's exact text, never on a skip. Claude runs in `--permission-mode auto`.
- A usage limit never parks an issue: the review pane goes on with the next reviewer in
  [your order](#who-reviews), and waits for a reset when all are at a limit. A HOLD never
  switches reviewers.
- After SHIP it implements at once, runs the diff audits, pushes a branch and opens a PR
  with "Your verification steps". Then it takes the next queued `Todo` issue of this repo,
  up to `--max N` issues (default 3).
- Staging runs only if the repo's own CLAUDE.md has a section like this:

  ```markdown
  ## Greenlight
  staging: make deploy-staging
  staging checks: make smoke-staging
  ```

**Always stops**, even in greenlight: merging any PR, pushing to main, force-push, tags,
releases, production deploys, deleting or overwriting data, anything touching money,
credentials or secrets, and scope questions. Claude parks the issue (`hopper status REF
needs-you` with the question, any work committed as `WIP (parked)` on the issue branch)
and moves on. It never runs `rex-pair skip` or `--dangerously-skip-permissions`; `open
--greenlight` refuses bypass flags.

Run one greenlight session per repo, and one checkout per session (a `git worktree` for a
second session on the same repo). Say "stop greenlight" to turn it off for the session.

Greenlight needs the hook that `rex-pair install` adds; `open --greenlight` refuses
without it. `rex-pair status` in a terminal shows the ordinary gate, so after 4 HOLD rounds
it can say "open" while a greenlight session's gate still blocks.

## Release-train lanes

Lanes ([#42](https://github.com/holtonma/rex-pair/issues/42)) build on hopper's lane
selection ([hopper#21](https://github.com/holtonma/hopper/issues/21)) and feed its conductor
([hopper#17](https://github.com/holtonma/hopper/issues/17)). See
[hopper's docs/conductor.md](https://github.com/holtonma/hopper/blob/main/docs/conductor.md)
for trains themselves.

A **lane** is a greenlight session that keeps going: it takes one item after another, with
no `--max`, and leaves each as a reviewed PR. A **conductor** session merges ready PRs
(**cars**) in trains and deploys them. Lanes never merge, deploy or run a `hopper train`
command that changes anything.

```sh
# The repo's .hopper/conductor.json on main has, say:
#   "lanes": {"count": 2, "reviewer": "codex", "fallback": ["agy-claude", "claude"]}
git -C ~/git/app worktree add ~/git/app-lane1 origin/main
git -C ~/git/app worktree add ~/git/app-lane2 origin/main
rex-pair open ~/git/app-lane1 --greenlight --lane 1
rex-pair open ~/git/app-lane2 --greenlight --lane 2
```

Each lane needs its own checkout (a `git worktree`); `open` doesn't make one. `--lane N`
takes no `--reviewers`, `--reviewer`, `--fallback`, `--name` or `--max`: they come from the
settings, which hopper reads from the default branch on GitHub. Options after `--` go to
Claude before the lane's first prompt. The reviewers are `lanes.reviewers`, an ordered
list, when the settings have it; otherwise `lanes.reviewer`, then `lanes.fallback`. Session
names leave the owner out, so run lanes for two owners' same-named repos on different
machines.

### How a lane works

| Step | What happens | Who does it |
|---|---|---|
| Start | `open --greenlight --lane N` gives a session named `lane-<repo>-<n>`. The count and the reviewers come from `lanes` in the repo's `.hopper/conductor.json`. | `rex-pair open`, `hopper train settings` |
| Pick | Bumped cars first, then the queue, then `ready-for-claude`, then other unblocked items by hopper priority. Skips `needs-owner`, `owner-task`, `store-release`, `wontfix` and Needs you. The claim is locked, so two lanes never take the same item. | `hopper lane next --claim` |
| Ready check | Before planning: is the goal clear, can the code locations be found, and is there no blocking owner question? If not, it parks with its questions and recommended answers. A bumped item skips this and works from the bump comment. | the lane |
| Plan | An issue gets a plan. A PR item (a Dependabot bump, say) gets a car brief: what changed upstream, breaking changes, what code uses it, what to test. A major bump parks for the owner. Review to SHIP, as in greenlight. | the lane, the reviewer |
| Work | In the lane's own checkout, before planning: a fresh branch from the default branch, or for a PR item, or an issue with an open PR, the PR's own head branch. A bumped car merges the default branch in (never a rebase). | the lane (`git switch`) |
| Audit | Commit, then a diff audit to SHIP at the PR's exact head, from the branch's merge-base when the review started elsewhere. | the lane, the reviewer |
| Hand off | Open the PR (or push to the PR item's branch), then `hopper done`. In review plus the review records make it a ready car; nothing extra is written on the PR. | the lane; `hopper train check` reads it |
| Next | Claude sends `rex-pair handoff` to the review pane and stops. The pane waits until Claude's pane is idle (Rex's program status says `idle` or `done`) and `hopper lane next` has an item (checking every `REX_PAIR_LANE_POLL` seconds, 10 minutes by default, when there is none), then sends `/clear` and the lane prompt, so each item starts with a clean context. Claude claims the item after `/clear`. | the review pane |

### When a lane waits instead of parking

| Situation | What the lane does |
|---|---|
| One reviewer hits a usage limit, or isn't signed in | The round reruns on the next reviewer that can run. |
| Every reviewer that can run is at its limit | The review pane waits for the first reset, however long, then runs the round itself. `rex-pair wait` prints a `limit:` line and goes on waiting. The lane never parks for this. Ctrl-C in the review pane ends a wait. |
| A park while in plan mode (8 rounds without SHIP, say) | The lane stops, as greenlight does: plan mode can't end without SHIP. Parks before planning (not ready, a major bump) move on to the next item. |

### Duet prep, when there is one

Duet prep is optional: it orders items, and it never blocks one. A lane works the same with
no prep at all.

| Part | How a lane uses it |
|---|---|
| Finding it | The newest comment whose first line is `Duet prep:` or `Duet prep (supersedes the one from YYYY-MM-DD):`. The author doesn't help, since preps post as the owner. Older preps are history. |
| `Planned at: <sha>` | If main has moved since, recheck paths before relying on them. |
| Labels | `duet-reviewed` means a prep exists, with one verdict: `ready-for-claude` or `needs-owner`. |
| Goal, In scope / Out of scope | The spec. |
| Owner answers | Override the prep wherever they differ. |
| Defaultable questions | Use the stated default unless an owner answer overrides it. |
| Blocking questions | Don't build what they block until answered; slices marked as able to start now are fine. |
| Where it lives, Acceptance checks, Overlaps | Check them first: they were true at the `Planned at` commit. |
| Size, Risks | Advisory. Hard rules still hold. |
| Prep and code disagree | The code on main wins; the PR says so. |

### Comments between lanes, the conductor and the owner

Everyone posts as the owner, so the first line says who wrote it.

| First line | Written by | Meaning |
|---|---|---|
| `Duet prep:` | Duet | A prep (see above). |
| `Owner answer:` | the owner, or the conductor's desk for the owner | An owner answer. So is any other owner comment newer than the prep that doesn't start with one of these markers. |
| `Lane park:` | a lane | The item is Needs you, with questions and recommended answers. Never an owner answer. |
| `Train bump:` | the conductor | The car conflicted, failed the train's tests or CI, or a train review named it. The item is back in Todo at the front of the queue, and the PR stays open. The lane merges main into the branch (never a rebase), fixes it, audits again at the new head with `--diff --base <new merge-base>`, and runs `hopper done` again. The plan's SHIP stands unless the fix changes the plan. |
| `Train revert:` | the conductor | A train failed verification and was reverted, maybe through no fault of this car. An issue car goes back to Todo: a new branch, the change reapplied, a new PR with the next review ID. A PR car (Dependabot) goes to Done, and the bump is left to Dependabot or the owner. |

## Status line

`rex-pair statusline` prints one line about this session's review for Claude Code's status
line, at the bottom of Claude's pane:

```
rex-pair ⏳ round 2 · codex · 1m12s
rex-pair ✋ HOLD · round 2 · 3 findings
rex-pair ✅ SHIP · round 2 · gate open
```

It finds the review of the plan Claude is writing in this session, or else the newest
review of this repo from the last 12 hours, and prints nothing when there is none. It
never prints an error. To turn it on, add this to `~/.claude/settings.json` (rex-pair
doesn't change your settings for you):

```json
{ "statusLine": { "type": "command", "command": "rex-pair statusline", "refreshInterval": 5 } }
```

`refreshInterval` keeps the timer moving while Claude waits for a round. If you already have
a status line script, add rex-pair's line to it; the input can be read only once:

```sh
input="$(cat)"
# ... your own line, from "$input" ...
printf '%s' "$input" | rex-pair statusline
```

## Reviewers

| Reviewer | Read-only by | Runs tests | Resumes its session |
|---|---|---|---|
| `codex` | OS sandbox: it can write only to a scratch folder made for each round and deleted after it | yes, from that folder | yes |
| `claude` | Claude Code policy: only Read, Grep, Glob; `--restricted`; no MCP | no | yes |
| `agy` | agy permission rules for that run only: everything but reading denied; refused on a repo with agy config beyond skill text | no | yes |
| `agy-claude` | the same as `agy`: it is agy, run on a Claude model (`claude-opus-5-5-medium` by default) | no | yes |

### Who reviews

There is one ordered list of reviewers. Every round and every audit runs on the first one that
can run at that moment. The default is `agy,codex,agy-claude,claude`; a reviewer you haven't
installed is skipped. Set your own in `~/.config/rex-pair/config.json`:

```json
{ "reviewers": ["codex", "agy", "agy-claude", "claude"] }
```

or for one session with `rex-pair open --reviewers codex,claude`. `REX_PAIR_REVIEWERS` does
the same from the environment, and wins over the file. `rex-pair reviewers` prints the order
and who can run now:

```
Order (from the built-in default); each round runs on the first one that is ready:
  agy         usage limit until 2026-12-14 18:05
  codex       ready
  agy-claude  not signed in: run 'agy login' in a Rex pane, not over SSH
  claude      ready
```

**Usage limits.** When a reviewer hits its limit, rex-pair records until when, in
`~/.local/state/rex-pair/limits/` (one small file per reviewer, shared by all your sessions),
and runs the same round again, as the next number, on the next reviewer that can run. Until
then every session skips it; after that it is back in its place. If the message names no reset
time, it is tried again after an hour. Having reviewed before in this review doesn't matter. If
every reviewer that can run is at a limit, the round waits for the first reset, however long,
and starts by itself; `rex-pair wait` waits along. If a record is wrong (you bought more usage,
say), delete its file: a waiting review notices within seconds.

**Not signed in.** Such a reviewer is skipped too, with the command that signs in. Run that in a
Rex pane on the machine itself: agy keeps a separate login for SSH sessions, which the review
pane doesn't see. A reviewer that fails a round over its sign-in is tried again after an hour,
or at once with `--reviewer`.

**A reviewer that fails by itself.** A round the reviewer crashes on, times out on, or ends
with no review at all is run again on the next reviewer, the same way, and every session skips
that reviewer for an hour (`rex-pair reviewers` shows why). A review that has no verdict line
is not that: it fails as before, for one retry. When no other reviewer can run, the round
simply fails; a retry started by hand then tries the failed reviewer again.

**One round on another reviewer.** `rex-pair review --run RUN --reviewer claude -- PLAN.md`
(or with `--diff`) tries claude first for that round. If it is at a limit, the order decides,
and one line says so.

Whenever the reviewer changes, the review keeps its ID, numbering and history. The new reviewer
always starts a fresh session, also when it reviewed earlier, and is pointed at the earlier
reviews. `claude` as a reviewer is its own headless session in the review pane, never the
session that wrote the plan. Each round's status (and `rex-pair wait`, `status`, `summary` and
the banner) names the reviewer that ran it. The gate counts SHIP from any reviewer for the
plan's exact text.

agy has two separate quotas, one for Gemini models and one for Claude and GPT models
(`agy usage` shows both). `agy-claude` is agy on a Claude model, so it can still run when `agy`
is at its limit.

**The older settings** still work, and mean "this one, then those": `REX_PAIR_REVIEWER` with
`REX_PAIR_FALLBACK`, and `open --reviewer NAME --fallback LIST`. Without a fallback, the rest
of the default order follows; `none` means no others. If your `~/.zshrc` sets them, they keep
working; `REX_PAIR_REVIEWERS` wins. Sessions that are already open keep their order; to change
one, `export REX_PAIR_REVIEWERS=codex,claude` in its review pane.

**Model and effort.** Each reviewer uses its CLI's default model unless you set
`REX_PAIR_AGY_MODEL`, `REX_PAIR_AGY_CLAUDE_MODEL`, `REX_PAIR_CODEX_MODEL` or
`REX_PAIR_CLAUDE_MODEL` (for example
`gemini-4-neon-high`, `gpt-6-astra` or `opus`; `agy models` lists agy's), and its reasoning
effort with `REX_PAIR_<REVIEWER>_EFFORT` (`low`, `medium`, `high`, `xhigh` or `max`).
`rex-pair open` checks them and passes them on to the review pane. Each round's status, and
`rex-pair summary`, record the model and effort it used. To set them in your shell profile,
keep a value already set (by `open` or on the command line) winning:

```sh
export REX_PAIR_AGY_MODEL="${REX_PAIR_AGY_MODEL:-gemini-4-neon-high}"
```

For one session, put the value on the command line instead:
`REX_PAIR_AGY_MODEL=gemini-4-neon-xhigh rex-pair open`. In a session that's already open,
`export` it in the review pane; the next round uses it. agy's model names include the
effort (`gemini-4-neon-medium`), so `REX_PAIR_AGY_MODEL` alone sets both. `agy-claude`
always runs a model: `REX_PAIR_AGY_CLAUDE_MODEL`, by default `claude-opus-5-5-medium`. An agy
model must be one `agy models` lists: otherwise that reviewer is skipped, and `doctor` and
`open` say so.

**agy** (Google's Antigravity CLI) runs with your own agy login. A run denies every action
but reading, whatever your agy settings allow. A repo's `.agents/skills` (agent skills,
such as openspec's) is fine. Anything else in a repo's agy config folder (`.agents/` and
similar) refuses the review, because agy would start an MCP server listed there; the message
names the file. It also refuses while your own agy config has MCP servers, hooks or plugins. See
[SECURITY.md](SECURITY.md). In a `git worktree` (or a checkout with its git folder elsewhere),
agy also gets read access to the git folders outside the repo, which it needs to read `.git`;
agy config there, or in the main checkout, refuses the same way.

## Configuration

| Variable | Default | |
|---|---|---|
| `REX_PAIR_REVIEWERS` | the config file, else `agy,codex,agy-claude,claude` | the reviewer order (see [Who reviews](#who-reviews)). `open` passes it on to the review pane |
| `REX_PAIR_REVIEWER`, `REX_PAIR_FALLBACK` | unset | the older way: this one, then those (`none`: no others) |
| `REX_PAIR_TIMEOUT` | `1200` | seconds per round before the reviewer is stopped |
| `REX_PAIR_RUBRIC` | built in | your own plan-review instructions |
| `REX_PAIR_CLAUDE_MODEL` | Claude Code's | model for the `claude` reviewer |
| `REX_PAIR_AGY_MODEL`, `REX_PAIR_CODEX_MODEL` | the CLI's | model for the `agy` / `codex` reviewer |
| `REX_PAIR_AGY_CLAUDE_MODEL` | `claude-opus-5-5-medium` | model for the `agy-claude` reviewer (one `agy models` lists) |
| `REX_PAIR_AGY_EFFORT`, `REX_PAIR_AGY_CLAUDE_EFFORT`, `REX_PAIR_CODEX_EFFORT`, `REX_PAIR_CLAUDE_EFFORT` | the CLI's | reasoning effort: `low`, `medium`, `high`, `xhigh` or `max` |
| `REX_PAIR_CODEX_BIN`, `REX_PAIR_CLAUDE_BIN`, `REX_PAIR_AGY_BIN` | `codex`, `claude`, `agy` | reviewer commands (`agy-claude` uses `REX_PAIR_AGY_BIN`) |
| `REX_PAIR_COLOR` | `auto` | colors in the review pane: `auto` (on a terminal), `always`, `never`; `NO_COLOR` turns them off |
| `REX_PAIR_NOTIFY` | `off` | when a round finishes: `on` (desktop notification and bell), `desktop`, `bell` or `off`. `open` passes it on to the review pane |
| `REX_PAIR_NOTIFY_BIN` | `osascript` on macOS, `notify-send` elsewhere | the desktop notifier command |
| `REX_PAIR_GREENLIGHT` | unset | `1` turns on greenlight mode in a Claude session; `open --greenlight` sets it, with `REX_PAIR_GREENLIGHT_MAX` |
| `REX_PAIR_LANE`, `REX_PAIR_LANE_REPO` | unset | the lane number and its `OWNER/REPO`; `open --lane` sets them |
| `REX_PAIR_LANE_POLL` | `600` | in `handoff`: seconds between checks for a new item |
| `REX_PAIR_HANDOFF_IDLE` | `1800` | in `handoff`: seconds to wait for Claude's pane to go idle before giving up |
| `REX_PAIR_PROGRAM_STATUS` | `auto` | report the review pane's state and reviewer chip to Rex (OSC 7501): `auto` (in a Rex pane on a terminal), `always`, `never` (no chip either); `rex-pair open` passes it on to the review pane |
| `REX_PAIR_PLANS` | `~/.claude/plans` | where Claude Code keeps plans |

## Coming from codex-review

If you installed the version from the blog post, it defined a `rex-pair` zsh function that hides
this command. Remove just that function (your `~/.zshrc` is backed up first), then reload:

```sh
./install.sh --migrate-legacy-zsh
unfunction rex-pair    # in shells that are already open, or open a new one
```

The old `codex-review` keeps working until you remove it; the two never share state.

## Uninstall

```sh
./install.sh --uninstall
```

This removes the hook, the rule and the installed copy. Your review history stays in
`~/.claude/plans/rex-pair-reviews/`.

## Troubleshooting

| Symptom | What to do |
|---|---|
| The gate never blocks | The session wasn't started with `rex-pair open` (it sets `REX_PAIR=1`), or the hook is missing. Run `rex-pair doctor`. |
| "stale lock from a process that is gone" | A review crashed. `rex-pair stop -- PLAN.md` clears it. |
| A round ended `failed` | The reviewer's own error is in the round's status and `wait` prints it. A usage limit or a sign-in problem goes on with the next reviewer by itself. |
| "no reviewer can run" | `rex-pair reviewers` says why for each one. |
| `wait` gave up (`REX_PAIR_WAIT_TIMEOUT`, default 1500 s) | The review may still be running. Run `wait` again, or end the review with `rex-pair stop --force -- PLAN.md`; plain `stop` refuses while it runs. |
| A round ended `timeout` (`REX_PAIR_TIMEOUT`) | The reviewer was already stopped. Run the next round, or raise the limit. |
| "could not remove the reviewer's scratch folder" | `rex-pair stop -- PLAN.md` tries again. |
| The right pane isn't at a shell prompt (a trust or sign-in prompt) | Answer it there. Claude stops and asks you when it sees one. |
| No skip hint when the gate blocks | Your Claude Code version doesn't show hook messages. Use the table under [Use](#use). |

## Files

Each plan's reviews are in `~/.claude/plans/rex-pair-reviews/<sha256 of the plan's path>/`;
`rex-pair dir -- PLAN.md` prints the folder. Under `runs/RUN/`:

- `run.json`: the plan, repo, base commit, reviewer and its session.
- `round-N.*`: a frozen copy of the plan, the prompt, the reviewer's events and stderr, the
  review and the status.
- `diff-N.*`: the same for diff audits, plus the `.patch` that was audited.

## FAQ

**Why not just switch Claude to another model after planning, or have Claude call Codex
itself?** You can, but that's a request Claude may skip. rex-pair adds a hook that refuses
`ExitPlanMode` for the plan's exact text until SHIP, 4 completed rounds, or your `skip`. The
reviewer also starts from a clean context with just the plan and the repo, not the author's
conversation, so it doesn't inherit the author's assumptions. It runs in its own CLI's
harness and read-only mode (Codex's sandbox can run your tests). Its tool calls and
exploration stay in its own pane and logs; Claude reads only the findings and the verdict.
And every round is kept on disk.

**Does it slow me down?** A round takes a few minutes, depending on the reviewer and the
plan. `REX_PAIR_TIMEOUT` caps it, and `skip` is there when you've already decided.

**Which reviewer should I use?** All you have, in [an order](#who-reviews). Codex is held
read-only by an OS sandbox and can run the tests. Use Claude if you don't have Codex; it's
read-only by policy and can't run tests. Use agy to review with your Google account; it's read-only by policy
too, and can't run tests.

**Does it work on Linux?** Yes, with Rex installed on the Linux machine. Add that machine as a
remote host in the Rex app on your Mac, and its sessions show up beside your local ones. CI runs
on macOS and Linux.

**Does it work outside Rex?** No. It drives Rex panes.

**Can the reviewer change my code?** No: see [Reviewers](#reviewers) for how each one is held
read-only, and [SECURITY.md](SECURITY.md) for the details.

**Can Claude get around the gate?** Claude could run `skip` itself. The gate makes that
unlikely, not impossible: see the accepted risk in [SECURITY.md](SECURITY.md).

## Security

The reviewer is treated as untrusted and runs read-only; plan text is data, never code; the gate
fails closed. `skip` is an escape hatch, not a security boundary. See [SECURITY.md](SECURITY.md)
for the threat model and how to report a vulnerability.

## Contributing

`make deps hooks check` sets up the tests and pre-commit checks. See
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
