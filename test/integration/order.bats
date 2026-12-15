#!/usr/bin/env bats
# The reviewer order, end to end: the real rex-pair, with stand-in reviewer commands that hit
# a usage limit while a file says so ($MOCK_LIMITS/NAME, holding the CLI's message). The first
# part is the acceptance list of issue #53, by number; each scenario runs in the default order
# and, for number 9, in the order an already open session has.
# shellcheck disable=SC2030,SC2031

load '../helpers'
load '../lib/cr'

setup() {
  cr_setup
  unset REX_PAIR_REVIEWER REX_PAIR_FALLBACK REX_PAIR_TEST_LIMIT_GIVEUP
  export MOCK_LIMITS="$BATS_TEST_TMPDIR/limits" MOCK_VERDICT=HOLD
  mkdir -p "$MOCK_LIMITS"
  BG=""
}

teardown() {
  [ -z "$BG" ] || kill "$BG" 2>/dev/null || true
}

LATER="You've hit your usage limit. Try again in 3 hours."
limited() { for r in "$@"; do printf '%s\n' "$LATER" >"$MOCK_LIMITS/$r"; done; }
# The reviewer's quota is back, and its recorded time has come.
reset_now() {
  rm -f "${MOCK_LIMITS:?}/${1:?}"
  limited_until "$1" "$(($(date +%s) - 1))"
}
records() { for r in "$@"; do limited_until "$r" "$(($(date +%s) + 10800))"; done; }
record_file() { printf '%s/.local/state/rex-pair/limits/%s.json' "$HOME" "$1"; }
cr_wait() { run "$CR" wait "$@" -- "$PLAN"; }
runjson() { jq -r "$2" "$(run_dir "$1")/run.json"; }
last_round() {
  local n=0
  while [ -e "$(run_dir "$1")/round-$((n + 1)).status.json" ]; do n=$((n + 1)); done
  printf '%s' "$n"
}
# Who gave the review's last round its verdict, e.g. "codex HOLD".
last_is() { jq -r '"\(.reviewer) \(.verdict)"' "$(run_dir "$1")/round-$(last_round "$1").status.json"; }
# A review whose rounds so far ran on each of the given reviewers.
used_all() { # RUN REVIEWER...
  local run="$1" r start=(--start)
  shift
  for r in "$@"; do
    "$CR" review ${start[@]+"${start[@]}"} --run "$run" --reviewer "$r" -- "$PLAN" >/dev/null || return 1
    start=()
  done
}

# ---- The acceptance list ----------------------------------------------------------------------
# Each scenario takes the order (first second third fourth) and runs in whatever environment
# gives that order, so 9 can repeat 2 to 7.

scenario_2() { # the first is limited: the second reviews, with nothing asked and nothing parked
  limited "$1"
  cr_start "acc2-$1-x"
  assert_success
  assert_equal "$(last_is "acc2-$1-x")" "$2 HOLD"
  assert_equal "$(last_round "acc2-$1-x")" 2
  cr_wait --run "acc2-$1-x" --round 1
  assert_success
  assert_line "fallback: round 1 failed on $1 (usage limit); round 2 runs on $2"
  assert_line --partial "skipped: $1 (usage limit until "
  assert_line "reviewer: $2"
  assert_line 'verdict: HOLD'
  # The next round knows already, and doesn't try the first one again.
  cr_round "acc2-$1-x"
  assert_success
  assert_equal "$(last_round "acc2-$1-x")" 3
  assert_equal "$(last_is "acc2-$1-x")" "$2 HOLD"
}

scenario_3() { # the first two: the third; all but the last: the last
  limited "$1" "$2"
  cr_start "acc3-$1-a"
  assert_success
  assert_equal "$(last_is "acc3-$1-a")" "$3 HOLD"
  limited "$3"
  cr_round "acc3-$1-a"
  assert_success
  assert_equal "$(last_is "acc3-$1-a")" "$4 HOLD"
}

scenario_4() { # used all four already, and only the last is free: it reviews
  used_all "acc4-$1-a" "$4" "$3" "$2" "$1"
  limited "$1" "$2" "$3"
  cr_round "acc4-$1-a"
  assert_success
  assert_equal "$(last_is "acc4-$1-a")" "$4 HOLD"
  # Round 5 failed on the first, and so on down the list; nothing was "already used".
  assert_equal "$(last_round "acc4-$1-a")" 8
  cr_wait --run "acc4-$1-a" --round 5
  assert_success
  assert_line "reviewer: $4"
  refute_output --partial 'no reviewer can run'
}

scenario_5() { # the second's reset passes: the next round goes back to it
  limited "$1" "$2"
  cr_start "acc5-$1-a"
  assert_equal "$(last_is "acc5-$1-a")" "$3 HOLD"
  reset_now "$2"
  cr_round "acc5-$1-a"
  assert_success
  assert_equal "$(last_is "acc5-$1-a")" "$2 HOLD"
  # And a success clears its record.
  assert [ ! -e "$(record_file "$2")" ]
  reset_now "$1"
  cr_round "acc5-$1-a"
  assert_equal "$(last_is "acc5-$1-a")" "$1 HOLD"
}

scenario_6() { # --reviewer NAME (here the second) while it is limited: goes on by itself
  limited "$2"
  run "$CR" review --start --run "acc6-$1-a" --reviewer "$2" -- "$PLAN"
  assert_success
  assert_equal "$(last_is "acc6-$1-a")" "$1 HOLD"
  # Known to be limited now: not even tried, and one line says so.
  run "$CR" review --run "acc6-$1-a" --reviewer "$2" -- "$PLAN"
  assert_success
  assert_output --partial "skipped $2 (usage limit until "
  assert_output --partial "); $1 reviews."
  assert_equal "$(last_round "acc6-$1-a")" 3
}

scenario_7() { # all four limited, the earliest reset over 12 hours away: waits, then runs
  local r t rd waiter until
  t="$(date +%s)"
  for r in "$1" "$2" "$4"; do printf 'usage limit; try again in 30 hours\n' >"$MOCK_LIMITS/$r"; done
  printf 'usage limit; try again in 13 hours\n' >"$MOCK_LIMITS/$3"
  MOCK_VERDICT=SHIP "$CR" review --start --run "acc7-$1-a" -- "$PLAN" >"$BATS_TEST_TMPDIR/bg.out" 2>&1 3>&- &
  BG=$!
  rd="$(run_dir "acc7-$1-a")"
  assert wait_for 60 test -e "$rd/limit-wait.json"
  assert_equal "$(last_round "acc7-$1-a")" 4
  # It waits for the third one, the earliest: 13 hours and the minute that is added.
  until="$(jq -r .until_epoch "$rd/limit-wait.json")"
  assert [ "$until" -ge $((t + 13 * 3600 + 60)) ]
  assert [ "$until" -le $((t + 13 * 3600 + 180)) ]
  # Claude's wait follows, with a time limit far shorter than the wait.
  REX_PAIR_WAIT_TIMEOUT=4 "$CR" wait --run "acc7-$1-a" --round 1 -- "$PLAN" >"$BATS_TEST_TMPDIR/w.out" 2>&1 3>&- &
  waiter=$!
  run "$CR" status -- "$PLAN"
  assert_output --partial 'round 5 waits for a usage limit until'
  sleep 6
  assert kill -0 "$waiter"
  assert kill -0 "$BG"
  # 13 hours later.
  reset_now "$3"
  wait "$BG"
  BG=""
  wait "$waiter"
  run cat "$BATS_TEST_TMPDIR/w.out"
  assert_line --regexp '^limit: every reviewer that can run is at its usage limit; round 5 starts by itself at [0-9T:-]+Z, or sooner$'
  assert_line "reviewer: $3"
  assert_line 'verdict: SHIP'
  assert_equal "$(last_is "acc7-$1-a")" "$3 SHIP"
  assert [ ! -e "$rd/limit-wait.json" ]
  cr_check
  assert_success
}

@test "acceptance 1: all four free: agy reviews" {
  cr_start acc1-0001
  assert_success
  assert_equal "$(last_is acc1-0001)" 'agy HOLD'
  assert_equal "$(last_round acc1-0001)" 1
}
@test "acceptance 2: agy limited: codex reviews, with nothing asked and nothing parked" {
  scenario_2 agy codex agy-claude claude
}
@test "acceptance 3: agy and codex limited: agy-claude; all but claude limited: claude" {
  scenario_3 agy codex agy-claude claude
}
@test "acceptance 4: a review that has used all four, with only claude free: claude reviews" {
  scenario_4 agy codex agy-claude claude
}
@test "acceptance 5: a reset passes: the next round goes back to the first free one" {
  scenario_5 agy codex agy-claude claude
}
@test "acceptance 6: --reviewer codex while codex is limited: goes on by itself" {
  scenario_6 agy codex agy-claude claude
}
@test "acceptance 7: all four limited for over 12 hours: waits, then runs by itself" {
  needs_proc_info
  scenario_7 agy codex agy-claude claude
}

@test "acceptance 8: two sessions hit limits at the same moment: the record stays right" {
  # Two plans, two reviews at once, both on the same four reviewers; each try in a new HOME.
  printf 'usage limit; try again in 2 hours\n' >"$MOCK_LIMITS/agy"
  printf 'usage limit; try again in 5 hours\n' >"$MOCK_LIMITS/codex"
  t="$(date +%s)"
  other="$PLANS/other-plan.md"
  printf '# Other\n' >"$other"
  for i in 1 2 3; do
    export HOME="$BATS_TEST_TMPDIR/home$i"
    mkdir -p "$HOME"
    "$CR" review --start --run "acc8-a-$i-xx" -- "$PLAN" >"$BATS_TEST_TMPDIR/a.out" 2>&1 3>&- &
    a=$!
    "$CR" review --start --run "acc8-b-$i-xx" -- "$other" >"$BATS_TEST_TMPDIR/b.out" 2>&1 3>&- &
    b=$!
    wait "$a"
    wait "$b"
    assert_equal "$(last_is "acc8-a-$i-xx")" 'agy-claude HOLD'
    assert_equal "$(jq -rs 'last.reviewer' "$(plan_dir "$other")/runs/acc8-b-$i-xx"/round-*.status.json)" agy-claude
    for pair in agy:7200 codex:18000; do
      off=$(($(limit_record_of "${pair%%:*}" .until) - t - ${pair#*:}))
      assert [ "$off" -ge 60 ]
      assert [ "$off" -le 240 ]
      assert_equal "$(limit_record_of "${pair%%:*}" .why)" limit
    done
    run find "$HOME/.local/state/rex-pair/limits" -type f
    assert_equal "${#lines[@]}" 2
  done
}

# The environment of a review pane opened before this version.
old_session() { export REX_PAIR_REVIEWER=agy REX_PAIR_FALLBACK=agy-claude,codex,claude; }
@test "acceptance 9.2: a session with the old settings: agy limited, agy-claude reviews" {
  old_session
  scenario_2 agy agy-claude codex claude
}
@test "acceptance 9.3: old settings: the third, then the last" {
  old_session
  scenario_3 agy agy-claude codex claude
}
@test "acceptance 9.4: old settings: all used, only claude free" {
  old_session
  scenario_4 agy agy-claude codex claude
}
@test "acceptance 9.5: old settings: back to the first free one after a reset" {
  old_session
  scenario_5 agy agy-claude codex claude
}
@test "acceptance 9.6: old settings: --reviewer on a limited one goes on, to agy too" {
  old_session
  scenario_6 agy agy-claude codex claude
}
@test "acceptance 9.7: old settings: all limited waits over 12 hours, then runs" {
  needs_proc_info
  old_session
  scenario_7 agy agy-claude codex claude
}

# ---- Fresh sessions ---------------------------------------------------------------------------

@test "codex, agy-claude, claude and back to codex: each starts fresh and reads the earlier reviews" {
  records agy
  cr_start rev-back-0001
  assert_equal "$(last_is rev-back-0001)" 'codex HOLD'
  limited codex
  cr_round rev-back-0001 # round 2 fails on codex, 3 is agy-claude's
  limited agy-claude
  cr_round rev-back-0001 # 4 fails on agy-claude, 5 is claude's
  assert_equal "$(last_is rev-back-0001)" 'claude HOLD'
  reset_now codex
  : >"$MOCK_LOG"
  cr_round rev-back-0001 # 6: codex again
  assert_success
  assert_equal "$(last_is rev-back-0001)" 'codex HOLD'
  rd="$(run_dir rev-back-0001)"
  # Not codex's own earlier session, nor claude's: a new one.
  run grep '^resume=' "$MOCK_LOG"
  assert_output 'resume='
  # It is given every earlier review, its own first one and the others'.
  run cat "$rd/round-6.prompt.txt"
  assert_line 'Earlier reviews in this review, some by another reviewer (read them):'
  for n in 1 3 5; do assert_line "  $rd/round-$n.review.md"; done
  assert_equal "$(runjson rev-back-0001 '[.switches[] | "\(.from)>\(.to) \(.reason)"] | join(", ")')" \
    'codex>agy-claude usage limit, agy-claude>claude usage limit, claude>codex first in the order'
  # Staying on the same reviewer still continues its session.
  : >"$MOCK_LOG"
  cr_round rev-back-0001
  run grep '^resume=' "$MOCK_LOG"
  assert_output 'resume=thread-mock-1'
}

# ---- The record -------------------------------------------------------------------------------

@test "limit record: no reset time means an hour; a later success removes it" {
  export REX_PAIR_REVIEWERS=codex,claude
  printf 'usage limit reached\n' >"$MOCK_LIMITS/codex"
  t="$(date +%s)"
  cr_start rev-rec-0001
  assert_equal "$(last_is rev-rec-0001)" 'claude HOLD'
  off=$(($(limit_record_of codex .until) - t))
  assert [ "$off" -ge 3600 ]
  assert [ "$off" -le 3660 ]
  reset_now codex
  cr_round rev-rec-0001
  assert_equal "$(last_is rev-rec-0001)" 'codex HOLD'
  assert [ ! -e "$(record_file codex)" ]
}

@test "limit record: a corrupt or absurd one is ignored, and rewritten by the next limit" {
  export REX_PAIR_REVIEWERS=codex,claude
  records codex
  i=0
  for bad in '{"why":"limit","unt' '[]' '' '{"why":"limit","until":"soon","seen":1}' '{"why":"limit","until":99999999999,"seen":1}'; do
    i=$((i + 1))
    printf '%s' "$bad" >"$(record_file codex)"
    cr_start "rev-bad-000$i"
    assert_success
    assert_equal "$(last_is "rev-bad-000$i")" 'codex HOLD'
  done
  printf '{"why":"limit","unt' >"$(record_file codex)"
  limited codex
  cr_round rev-bad-0005
  assert_equal "$(last_is rev-bad-0005)" 'claude HOLD'
  assert_equal "$(limit_record_of codex .why)" limit
}

@test "limit record: a limit shared by another session is seen without a failed round" {
  records agy codex
  cr_start rev-shr-0001
  assert_success
  assert_output --partial 'skipped agy (usage limit until '
  assert_equal "$(last_round rev-shr-0001)" 1
  assert_equal "$(last_is rev-shr-0001)" 'agy-claude HOLD'
  # A first round is no switch, whoever is first in the order.
  assert_equal "$(runjson rev-shr-0001 '.switches // [] | length')" 0
}

@test "limit record: if it can't be saved, the round isn't rerun over and over" {
  export REX_PAIR_REVIEWERS=codex,claude
  mkdir -p "$HOME/.local/state"
  : >"$HOME/.local/state/rex-pair" # a file where the folder goes
  limited codex
  cr_start rev-ro-00001
  assert_failure
  assert_output --partial "can't be written; not rerunning"
  assert_equal "$(last_round rev-ro-00001)" 1
}

@test "waiting from the start: every reviewer known to be limited; another session's success ends it" {
  needs_proc_info
  records agy codex agy-claude claude
  "$CR" review --start --run rev-ws-0001 -- "$PLAN" >"$BATS_TEST_TMPDIR/bg.out" 2>&1 3>&- &
  BG=$!
  assert wait_for 30 test -e "$(run_dir rev-ws-0001)/limit-wait.json"
  # The status line says so too.
  run env NO_COLOR=1 "$CR" statusline <<<"$(jq -n --arg d "$TREPO" '{workspace: {current_dir: $d}}')"
  assert_output --partial 'round 1 · all at usage limits until'
  rm -f "${HOME:?}/.local/state/rex-pair/limits/claude.json"
  wait "$BG"
  BG=""
  assert_equal "$(last_is rev-ws-0001)" 'claude HOLD'
  assert_equal "$(last_round rev-ws-0001)" 1
}

# ---- Not signed in, or not installed (#50) ------------------------------------------------------

@test "not signed in: skipped before the round, with how to sign in" {
  export MOCK_AGY_SIGNED_OUT=1 MOCK_CODEX_LOGIN='Not logged in'
  cr_start rev-si-0001
  assert_success
  assert_output --partial "agy (not signed in: run 'agy login' in a Rex pane, not over SSH)"
  assert_output --partial "codex (not signed in: run 'codex login' in a Rex pane, not over SSH)"
  assert_equal "$(last_is rev-si-0001)" 'claude HOLD'
  assert_equal "$(last_round rev-si-0001)" 1
  cr_wait --run rev-si-0001 --round 1
  assert_line --partial "skipped: agy (not signed in: run 'agy login'"
}

@test "not signed in: a round that hangs at a sign-in prompt ends at once and goes on" {
  export MOCK_AGY_ASKS=1 REX_PAIR_REVIEWERS=agy,codex
  t="$(date +%s)"
  cr_start rev-si-0002
  assert_success
  assert [ $(($(date +%s) - t)) -lt 60 ]
  assert_equal "$(status_of rev-si-0002 outcome round-1)" failed
  assert_equal "$(status_of rev-si-0002 error round-1)" "agy is not signed in: run 'agy login' in a Rex pane, not over SSH"
  assert_equal "$(last_is rev-si-0002)" 'codex HOLD'
  cr_wait --run rev-si-0002 --round 1
  assert_line 'fallback: round 1 failed on agy (not signed in); round 2 runs on codex'
  # The same for a CLI that fails with its own message.
  MOCK_FAIL_EVENT='401 Unauthorized' REX_PAIR_REVIEWERS=codex,claude cr_round rev-si-0002
  assert_equal "$(last_is rev-si-0002)" 'claude HOLD'
}

@test "not signed in: a review about signing in is only a review" {
  printf 'Authentication required: paste the authorization code. Not signed in.\n\nVERDICT: HOLD\n' >"$BATS_TEST_TMPDIR/body"
  export MOCK_BODY_FILE="$BATS_TEST_TMPDIR/body" MOCK_SLEEP=2
  for r in agy codex claude; do
    REX_PAIR_REVIEWERS="$r" cr_start "rev-si-3-$r"
    assert_success
    assert_equal "$(last_is "rev-si-3-$r")" "$r HOLD"
  done
}

@test "nobody can run, and not because of a limit: refused with each reason, and wait says so" {
  export MOCK_AGY_ASKS=1 REX_PAIR_CODEX_BIN=/nonexistent/codex REX_PAIR_REVIEWERS=agy,codex
  cr_start rev-no-0001
  assert_failure
  assert_equal "$(last_round rev-no-0001)" 1
  cr_wait --run rev-no-0001 --round 1
  assert_failure
  assert_line --partial "fallback: no reviewer can run: agy (not signed in: run 'agy login'"
  assert_line --partial 'codex (codex is not on PATH'
  # The next round can't start at all; wait reports that too.
  cr_round rev-no-0001
  assert_failure
  assert_output --partial 'no reviewer can run: agy (not signed in'
  cr_wait --run rev-no-0001 --round 2
  assert_failure
  assert_output --partial 'round-2 did not start: no reviewer can run'
}

@test "one at a limit, the rest unable to run: waits for the limit, not exhausted" {
  export REX_PAIR_TEST_LIMIT_GIVEUP=1 MOCK_AGY_SIGNED_OUT=1 REX_PAIR_CLAUDE_BIN=/nonexistent/claude
  limited codex
  cr_start rev-no-0002
  assert_failure
  assert_equal "$(status_of rev-no-0002 limit_wait.next round-1)" 2
  assert_equal "$(status_of rev-no-0002 'fallback_exhausted // "none"' round-1)" none
}

# ---- A reviewer that fails by itself -----------------------------------------------------------
# It crashed, timed out or left no review: skipped for an hour, and the round goes on.

# REX_PAIR_<NAME>_BIN for a reviewer that passes its checks, then crashes in every review.
crashing() { # NAME VARIABLE
  local f="$BATS_TEST_TMPDIR/crash-$1"
  # shellcheck disable=SC2016 # expanded by the wrapper
  printf '%s\n' '#!/bin/bash' "real=$(printf '%q' "$REPO_ROOT/test/fixtures/bin/$1")" \
    'case " $* " in *" --help "* | " login "* | " auth "* | *" models "*) exec "$real" "$@" ;; esac' \
    'echo "panic: the reviewer crashed (exit 101)" >&2' 'exit 101' >"$f"
  chmod +x "$f"
  export "$2=$f"
}

@test "agy failing in a git worktree goes to codex, with nothing asked or parked" {
  WT="$BATS_TEST_TMPDIR/wt"
  git -C "$TREPO" worktree add -q "$WT" 2>/dev/null
  export REX_PAIR_REPO="$WT" MOCK_AGY_DENY_GIT=1
  cr_start rev-err-wt01
  assert_success
  assert_output --partial 'fallback reviewer error on agy: rerunning as round 2 on codex'
  assert_equal "$(status_of rev-err-wt01 outcome round-1)" invalid
  assert_equal "$(last_is rev-err-wt01)" "codex HOLD"
  cr_wait --run rev-err-wt01 --round 1
  assert_success
  assert_line 'fallback: round 1 failed on agy (reviewer error); round 2 runs on codex'
  assert_line 'verdict: HOLD'
  refute_output --partial 'no reviewer can run'
  # Known now: the next round skips agy, and says why.
  cr_round rev-err-wt01
  assert_success
  assert_output --partial 'skipped agy (failed its last round (no review: jetski: no output produced'
  assert_equal "$(last_is rev-err-wt01)" "codex HOLD"
  run "$CR" reviewers
  assert_line --regexp '^  agy +failed its last round \(no review: jetski: no output produced.*\); skipped until '
  assert_line --regexp '^  codex +ready$'
  run "$CR" summary --run rev-err-wt01 -- "$PLAN"
  assert_output --partial 'then codex from round 2 (reviewer error)'
}

@test "a reviewer that crashes: the round goes on to the next, and later rounds skip it for an hour" {
  crashing codex REX_PAIR_CODEX_BIN
  export REX_PAIR_REVIEWERS=codex,claude
  t="$(date +%s)"
  cr_start rev-err-cr01
  assert_success
  assert_equal "$(status_of rev-err-cr01 outcome round-1)" failed
  assert_equal "$(status_of rev-err-cr01 fallback.why round-1)" 'reviewer error'
  assert_equal "$(last_is rev-err-cr01)" "claude HOLD"
  assert_equal "$(limit_record_of codex .why)" error
  assert_equal "$(limit_record_of codex .detail)" 'exit code 101: panic: the reviewer crashed (exit 101)'
  until="$(limit_record_of codex .until)"
  assert [ "$until" -ge $((t + 3600)) ]
  assert [ "$until" -le $((t + 3660)) ]
  cr_round rev-err-cr01
  assert_success
  assert_equal "$(last_is rev-err-cr01)" "claude HOLD"
  assert_equal "$(last_round rev-err-cr01)" 3
  # Asked for by name, the record is ignored: the user may have fixed it.
  export REX_PAIR_CODEX_BIN="$REPO_ROOT/test/fixtures/bin/codex"
  run "$CR" review --run rev-err-cr01 --reviewer codex -- "$PLAN"
  assert_success
  assert_equal "$(last_is rev-err-cr01)" "codex HOLD"
  assert [ ! -e "$(record_file codex)" ]
}

@test "two broken reviewers: each tried once, then an ordinary failed round, not a park" {
  crashing codex REX_PAIR_CODEX_BIN
  crashing claude REX_PAIR_CLAUDE_BIN
  export REX_PAIR_REVIEWERS=codex,claude
  cr_start rev-err-cr02
  assert_failure
  assert_output --partial 'fallback reviewer error on claude; no other reviewer can run now: codex (failed its last round (exit code 101'
  assert_equal "$(last_round rev-err-cr02)" 2
  assert_equal "$(status_of rev-err-cr02 'fallback_exhausted // "none"' round-2)" none
  cr_wait --run rev-err-cr02 --round 1
  assert_failure
  assert_line 'fallback: round 1 failed on codex (reviewer error); round 2 runs on claude'
  assert_line 'outcome: failed'
  refute_output --partial 'no reviewer can run'
  # The retry by hand tries the first one again (here fixed), rather than refusing.
  export REX_PAIR_CODEX_BIN="$REPO_ROOT/test/fixtures/bin/codex"
  cr_round rev-err-cr02
  assert_success
  assert_output --partial 'no other reviewer is free; trying codex again after its failed round.'
  assert_equal "$(last_is rev-err-cr02)" "codex HOLD"
}

@test "a review without a verdict is no reviewer error: left to the usual retry" {
  export REX_PAIR_REVIEWERS=codex,claude
  MOCK_VERDICT=none cr_start rev-err-iv01
  assert_failure
  assert_equal "$(status_of rev-err-iv01 outcome round-1)" invalid
  assert_equal "$(last_round rev-err-iv01)" 1
  assert [ ! -e "$(record_file codex)" ]
}

@test "a reviewer that times out: the round goes on to the next" {
  export REX_PAIR_REVIEWERS=agy,codex
  REX_PAIR_TIMEOUT=2 MOCK_SLEEP=6 cr_start rev-err-to01
  # agy timed out; codex too (the same sleep), and with nobody left it ends there.
  assert_equal "$(status_of rev-err-to01 outcome round-1)" timeout
  assert_equal "$(status_of rev-err-to01 fallback.reviewer round-1)" codex
  assert_equal "$(status_of rev-err-to01 reviewer round-2)" codex
  assert_equal "$(last_round rev-err-to01)" 2
  assert_output --partial 'fallback reviewer error on agy: rerunning as round 2 on codex'
  run limit_record_of agy .detail
  assert_output --regexp '^timed out after [0-9]+s$'
}

# ---- Where the order comes from ----------------------------------------------------------------

@test "reviewers: prints the order and each one's state" {
  records codex
  export MOCK_AGY_SIGNED_OUT=1 REX_PAIR_CLAUDE_BIN=/nonexistent/claude REX_PAIR_REVIEWERS=codex,agy,claude
  run "$CR" reviewers
  assert_success
  assert_line --partial 'Order (from REX_PAIR_REVIEWERS)'
  assert_line --regexp '^  codex +usage limit until [0-9-]+ [0-9:]+$'
  assert_line --regexp "^  agy +not signed in: run 'agy login'"
  assert_line --regexp "^  claude +can't run: claude is not on PATH"
  # doctor reads the same.
  run "$CR" doctor
  assert_line --partial 'warn  reviewer codex: usage limit until'
  assert_line --partial "warn  reviewer agy: not signed in: run 'agy login'"
  assert_line --partial 'ok    reviewer order: codex, then agy, then claude (from REX_PAIR_REVIEWERS)'
}

order_is() { # EXPECTED; with the caller's environment
  run "$CR" reviewers
  assert_success
  assert_equal "$(printf '%s\n' "$output" | awk 'NR > 1 { print $1 }' | paste -sd, -)" "$1"
}

@test "order: built in, the config file, the old variables, REX_PAIR_REVIEWERS" {
  order_is agy,codex,agy-claude,claude
  mkdir -p "$HOME/.config/rex-pair"
  printf '{"reviewers": ["claude", "codex"]}\n' >"$HOME/.config/rex-pair/config.json"
  order_is claude,codex
  # The old variables: this one, then those; without those, the rest of the default.
  REX_PAIR_REVIEWER=agy REX_PAIR_FALLBACK=agy-claude,codex,claude order_is agy,agy-claude,codex,claude
  REX_PAIR_REVIEWER=codex REX_PAIR_FALLBACK=none order_is codex
  REX_PAIR_REVIEWER=codex REX_PAIR_FALLBACK=codex,claude order_is codex,claude
  REX_PAIR_REVIEWER=agy order_is agy,claude,codex
  REX_PAIR_FALLBACK=claude order_is codex,claude
  # REX_PAIR_REVIEWERS wins over all of them.
  REX_PAIR_REVIEWERS=agy-claude,agy REX_PAIR_REVIEWER=codex REX_PAIR_FALLBACK=claude order_is agy-claude,agy
  # Bad ones say where they come from.
  REX_PAIR_REVIEWERS='codex,,x' run "$CR" reviewers
  assert_failure
  assert_output --partial 'REX_PAIR_REVIEWERS must be reviewers separated by commas'
  printf '{"reviewers": "codex"}\n' >"$HOME/.config/rex-pair/config.json"
  run "$CR" reviewers
  assert_failure
  assert_output --partial 'config.json must be JSON like'
}
