#!/usr/bin/env bats
# Release-train lanes: open --greenlight --lane N (settings from hopper), handoff in the
# review pane, and the wait for a usage-limit reset in a lane. Mock rex and hopper record
# what they were asked; nothing here talks to GitHub or a real Rex.
# shellcheck disable=SC2030,SC2031

load '../helpers'
load '../lib/cr'

bats_require_minimum_version 1.5.0

setup() {
  cr_setup
  BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$BIN"
  ln -s "$REPO_ROOT/test/fixtures/bin/rex" "$BIN/rex"
  ln -s "$REPO_ROOT/test/fixtures/bin/hopper" "$BIN/hopper"
  export PATH="$BIN:$PATH"
  export SHELL=/bin/zsh
  export MOCK_HOPPER_SETTINGS='{"repo":"o/app","branch":"main","settings":{"version":1,"lanes":{"count":3,"reviewer":"codex","fallback":["claude"]}}}'
  PAUSE="$BATS_TEST_TMPDIR/pause"
  mkdir -p "$PAUSE"
}

teardown() {
  for f in "$PAUSE"/*.reached; do [[ -e "$f" ]] && : >"${f%.reached}.go"; done
  return 0
}

# The argv of mock call $2 (new | split | send | ...) of tool $1 (rex | hopper).
mock_call() {
  [ -f "$MOCK_LOG" ] || return 0
  awk -v t="--- $1" -v c="$2" '$0 == t { getline; if (t == "--- hopper") getline; on = ($0 == c) } $0 ~ /^--- / && $0 != t { on = 0 } on' "$MOCK_LOG"
}
rex_call() { mock_call rex "$1"; }
settings() { MOCK_HOPPER_SETTINGS="$1"; }
cr_wait() { run "$CR" wait "$@" -- "$PLAN"; }

# ---- open --greenlight --lane ----------------------------------------------------------------

@test "open --lane: settings from hopper in the repo, lane env in both panes, the lane prompt" {
  cr_install
  run "$CR" open "$TREPO" --greenlight --lane 2
  assert_success
  assert_output --partial 'lane 2 of o/app (reviewer codex, fallback claude); it keeps taking items.'
  refute_output --partial 'up to'
  # hopper ran in the repo folder.
  run grep -Fx "cwd=$TREPO" "$MOCK_LOG"
  assert_success
  run rex_call new
  assert_line lane-app-2
  assert_line REX_PAIR_REVIEWER=codex
  assert_line REX_PAIR_FALLBACK=claude
  assert_line REX_PAIR_LANE=2
  assert_line REX_PAIR_LANE_REPO=o/app
  refute_output --partial GREENLIGHT
  run rex_call split
  assert_line REX_PAIR_GREENLIGHT=1
  assert_line REX_PAIR_FALLBACK=claude
  assert_line REX_PAIR_LANE=2
  assert_line REX_PAIR_LANE_REPO=o/app
  refute_output --partial REX_PAIR_GREENLIGHT_MAX
  assert_line --permission-mode
  assert_line lane-app-2
  # The lane prompt is Claude's last argument.
  assert_equal "$(printf '%s\n' "$output" | tail -n 1)" 'rex-pair lane: take the next item.'
}

@test "open --lane: a warning on hopper's stderr doesn't spoil its JSON, and shows when it fails" {
  cr_install
  MOCK_HOPPER_STDERR='gh: a new release is available' run "$CR" open "$TREPO" --greenlight --lane 1
  assert_success
  refute_output --partial 'a new release'
  MOCK_HOPPER_STDERR='hopper: no settings on main' MOCK_HOPPER_SETTINGS_EXIT=1 run "$CR" open "$TREPO" --greenlight --lane 1
  assert_failure
  assert_output --partial "lane settings: hopper: no settings on main"
}

@test "open --lane: Claude options after -- come before the lane prompt" {
  cr_install
  run "$CR" open "$TREPO" --greenlight --lane 1 -- --model opus
  assert_success
  run rex_call split
  assert_equal "$(printf '%s\n' "$output" | tail -n 3 | paste -sd' ' -)" '--model opus rex-pair lane: take the next item.'
}

@test "open --lane: no fallback in the settings means none; the reviewer comes from them" {
  cr_install
  settings '{"repo":"o/app","branch":"main","settings":{"lanes":{"count":1,"reviewer":"claude"}}}'
  REX_PAIR_REVIEWER=codex REX_PAIR_FALLBACK=codex run "$CR" open "$TREPO" --greenlight --lane 1
  assert_success
  assert_output --partial 'reviewer claude, fallback none'
  run rex_call new
  assert_line REX_PAIR_REVIEWER=claude
  assert_line REX_PAIR_FALLBACK=none
}

@test "open --lane: session names from odd repo names, cut to 64 characters" {
  cr_install
  for pair in 'O/My_Weird..App-|lane-my-weird-app-1' 'o/___|lane-repo-1' \
    "o/$(printf 'a%.0s' $(seq 80))|lane-$(printf 'a%.0s' $(seq 57))-1"; do
    settings "{\"repo\":\"${pair%%|*}\",\"branch\":\"main\",\"settings\":{\"lanes\":{\"count\":1,\"reviewer\":\"codex\"}}}"
    rm -f "$MOCK_LOG"
    run "$CR" open "$TREPO" --greenlight --lane 1
    assert_success
    run rex_call new
    want="${pair#*|}"
    assert_line "$want"
    assert [ "${#want}" -le 64 ]
  done
}

@test "open --lane: refused before rex for bad options, numbers and settings" {
  cr_install
  for args in "--lane 1" "--greenlight --lane 1 --max 2" "--greenlight --lane 1 --reviewer claude" \
    "--greenlight --lane 1 --fallback none" "--greenlight --lane 1 --name x" "--greenlight --lane 0" \
    "--greenlight --lane 21" "--greenlight --lane x" "--greenlight --lane 01" "--greenlight --lane 4"; do
    rm -f "$MOCK_LOG"
    # shellcheck disable=SC2086
    run "$CR" open "$TREPO" $args
    assert_failure
    run rex_call new
    assert_output ''
  done
  run "$CR" open "$TREPO" --greenlight --lane 4
  assert_output --partial 'o/app has 3 lane(s)'
  rm -f "$MOCK_LOG"
  settings '{"repo":"o/app","branch":"main","settings":{"version":1}}'
  run "$CR" open "$TREPO" --greenlight --lane 1
  assert_failure
  assert_output --partial 'no lanes in .hopper/conductor.json'
  settings '{"repo":"o/app","branch":"main","settings":{"lanes":{"count":1,"reviewer":"codex","fallback":["codex"]}}}'
  run "$CR" open "$TREPO" --greenlight --lane 1
  assert_failure
  assert_output --partial '.hopper/conductor.json lanes.fallback must not name the reviewer itself'
  MOCK_HOPPER_SETTINGS='hopper: no .hopper/conductor.json on main' MOCK_HOPPER_SETTINGS_EXIT=1 run "$CR" open "$TREPO" --greenlight --lane 1
  assert_failure
  assert_output --partial "hopper couldn't read this repo's lane settings: hopper: no .hopper/conductor.json on main"
  run rex_call new
  assert_output ''
}

@test "open --lane: no hopper on PATH is a clear error" {
  cr_install
  rm "$BIN/hopper"
  run env PATH="$BIN:/usr/bin:/bin" "$CR" open "$TREPO" --greenlight --lane 1
  assert_failure
  assert_output --partial 'needs the hopper command'
}

# ---- handoff ----------------------------------------------------------------------------------

handoff() {
  run env REX_PAIR_LANE=1 REX_PAIR_LANE_REPO=o/app REX_PAIR_TEST_HANDOFF_STEP=0 REX_PAIR_LANE_POLL=0 \
    "$CR" handoff --session session:s1 --pane block:claude "$@"
}

@test "handoff: waits for idle, then sends /clear and the lane prompt to Claude's pane" {
  printf '%s\n' working working idle idle idle >"$BATS_TEST_TMPDIR/states"
  export MOCK_REX_STATUS="$BATS_TEST_TMPDIR/states"
  handoff
  assert_success
  assert_output --partial "waiting for Claude's pane to be idle (it is working)"
  assert_output --partial 'next in o/app: o/app#7'
  assert_output --partial 'sent /clear and "rex-pair lane: take the next item."'
  # The sends, in order, all with the session and the block.
  run awk '$0 == "--- rex" { getline; c = $0; if (c == "send" || c == "send-key") { getline a; getline b; getline s; getline d; getline x; print c, a, b, s, d, x } }' "$MOCK_LOG"
  assert_output "send -s session:s1 -b block:claude /clear
send-key -s session:s1 -b block:claude enter
send -s session:s1 -b block:claude rex-pair lane: take the next item.
send-key -s session:s1 -b block:claude enter"
  # hopper was asked read-only: no --claim.
  run mock_call hopper lane
  assert_line next
  assert_line o/app
  refute_line --claim
}

@test "handoff: nothing to take waits and checks again; a hopper error too" {
  printf '%s\n' 3 3 1 0 >"$BATS_TEST_TMPDIR/codes"
  export MOCK_HOPPER_LANE_EXITS="$BATS_TEST_TMPDIR/codes"
  handoff
  assert_success
  assert_output --partial 'nothing to take in o/app; checking every 0 s'
  assert_output --partial 'hopper lane next failed: hopper: GitHub said no'
  assert_output --partial 'sent /clear'
  assert_equal "$(grep -c '^--- hopper$' "$MOCK_LOG")" 4
}

@test "handoff: only idle or done count; a blocked pane never gets keys" {
  printf '%s\n' blocked >"$BATS_TEST_TMPDIR/states"
  export MOCK_REX_STATUS="$BATS_TEST_TMPDIR/states"
  REX_PAIR_HANDOFF_IDLE=0 handoff
  assert_failure
  assert_output --partial "did not go idle in 0 s; nothing was sent"
  run rex_call send
  assert_output ''
  # No records at all isn't idle either; done is.
  printf '%s\n' none >"$BATS_TEST_TMPDIR/states"
  REX_PAIR_HANDOFF_IDLE=0 handoff
  assert_failure
  printf '%s\n' 'done' >"$BATS_TEST_TMPDIR/states"
  handoff
  assert_success
}

@test "handoff: refused outside a lane's pane, or with a bad session or pane" {
  run "$CR" handoff --session session:s1 --pane block:claude
  assert_failure
  assert_output --partial "handoff runs in a lane's review pane"
  handoff --pane 'block:x;rm'
  assert_failure
  run env REX_PAIR_LANE_REPO=o/app "$CR" handoff --session nope --pane block:claude
  assert_failure
  assert_output --partial 'needs --session'
  run env REX_PAIR_LANE_REPO='o/app;x' "$CR" handoff --session session:s1 --pane block:claude
  assert_failure
  assert [ ! -e "$MOCK_LOG" ]
}

# ---- Waiting for a usage-limit reset in a lane -----------------------------------------------

SOON="You've hit your usage limit. Try again in 5 minutes."

# Run review args in the background as a lane's review pane, stopping at limit-woke.
lane_bg() { # FALLBACK REVIEW-ARGS...
  local fb="$1"
  shift
  REX_PAIR_LANE=1 REX_PAIR_FALLBACK="$fb" REX_PAIR_TEST_LIMIT_SLEEP=0 \
    REX_PAIR_TEST_PAUSE=limit-woke REX_PAIR_TEST_PAUSE_DIR="$PAUSE" \
    MOCK_FAIL_EVENT="$SOON" MOCK_FAIL_UNTIL="$BATS_TEST_TMPDIR/reset" MOCK_IS_ERROR="$SOON" \
    "$CR" review "$@" -- "$PLAN" >"$BATS_TEST_TMPDIR/bg.out" 2>&1 3>&- &
  BG=$!
}

@test "limit wait: a one-reviewer lane waits on round 1, then reruns it; wait follows" {
  lane_bg none --start --run lane-lw-0001
  assert wait_for 30 test -e "$PAUSE/limit-woke.reached"
  rd="$(run_dir lane-lw-0001)"
  assert_equal "$(jq -r '.outcome' "$rd/round-1.status.json")" failed
  assert_equal "$(jq -r '.limit.reviewer' "$rd/round-1.status.json")" codex
  assert_equal "$(jq -r '.limit.reset_epoch | type' "$rd/round-1.status.json")" number
  assert_equal "$(jq -r '.limit_wait | "\(.reviewer) \(.next)"' "$rd/round-1.status.json")" 'codex 2'
  # The limit resets; the pane goes on.
  : >"$BATS_TEST_TMPDIR/reset"
  : >"$PAUSE/limit-woke.go"
  wait "$BG"
  run cat "$BATS_TEST_TMPDIR/bg.out"
  assert_output --partial 'limit every reviewer is at its usage limit; waiting until'
  assert_output --partial 'then round 2 runs on codex'
  assert_equal "$(jq -r '.verdict' "$rd/round-2.status.json")" SHIP
  assert_equal "$(jq -r '.limit_waits' "$rd/run.json")" 1
  assert_equal "$(jq -r '.switches // [] | length' "$rd/run.json")" 0
  cr_wait --run lane-lw-0001 --round 1
  assert_success
  assert_line --regexp '^limit: every reviewer is at its usage limit; round 2 runs on codex at [0-9T:-]+Z$'
  assert_line 'outcome: ok'
  assert_line 'verdict: SHIP'
  # The summary records the wait.
  run "$CR" summary --run lane-lw-0001 -- "$PLAN"
  assert_output --regexp 'usage limit; waited until [0-9T:-]+Z for round 2 on codex'
}

@test "limit wait: codex then claude both limited; resumes with the lane's own reviewer" {
  MOCK_VERDICT=HOLD cr_start lane-lw-0002
  lane_bg claude --run lane-lw-0002
  assert wait_for 30 test -e "$PAUSE/limit-woke.reached"
  rd="$(run_dir lane-lw-0002)"
  assert_equal "$(jq -r '.reviewer' "$rd/round-3.status.json")" claude
  assert_equal "$(jq -r '.limit_wait | "\(.reviewer) \(.next)"' "$rd/round-3.status.json")" 'codex 4'
  : >"$BATS_TEST_TMPDIR/reset"
  : >"$PAUSE/limit-woke.go"
  wait "$BG"
  assert_equal "$(jq -r '.reviewer' "$rd/round-4.status.json")" codex
  assert_equal "$(jq -r '.verdict' "$rd/round-4.status.json")" SHIP
  assert_equal "$(jq -r '.switches[-1] | "\(.from) \(.to) \(.reason)"' "$rd/run.json")" 'claude codex limit reset'
  cr_wait --run lane-lw-0002 --round 2
  assert_success
  assert_line 'fallback: round 2 failed on codex (usage limit); round 3 runs on claude'
  assert_line --partial 'limit: every reviewer is at its usage limit; round 4 runs on codex at'
  assert_line 'reviewer: codex'
}

@test "limit wait: a fresh wait for the round the pane will run follows the wait" {
  lane_bg none --start --run lane-lw-0008
  assert wait_for 30 test -e "$PAUSE/limit-woke.reached"
  # Round 2 doesn't exist yet. Without the wait in round 1's status, a 2 s wait limit
  # would give up while the pane is still asleep (held here past that limit).
  REX_PAIR_WAIT_TIMEOUT=2 "$CR" wait --run lane-lw-0008 --round 2 -- "$PLAN" >"$BATS_TEST_TMPDIR/w.out" 2>&1 3>&- &
  WP=$!
  sleep 4
  : >"$BATS_TEST_TMPDIR/reset"
  : >"$PAUSE/limit-woke.go"
  wait "$BG"
  code=0
  wait "$WP" || code=$?
  run cat "$BATS_TEST_TMPDIR/w.out"
  assert_equal "$code" 0
  assert_line 'verdict: SHIP'
  assert_line 'reviewer: codex'
}

@test "limit wait: after the waiting pane ended, a fresh wait reports a round retried by hand" {
  lane_bg none --start --run lane-lw-0009
  assert wait_for 30 test -e "$PAUSE/limit-woke.reached"
  kill "$BG"
  wait "$BG" || true
  # The retry runs on claude, not the reviewer the wait named. It is held after taking the
  # lock, before round 2's status exists, while the fresh wait starts.
  rm -f "$PAUSE"/*.reached "$PAUSE"/*.go
  REX_PAIR_TEST_PAUSE=lock-taken REX_PAIR_TEST_PAUSE_DIR="$PAUSE" \
    "$CR" review --run lane-lw-0009 --reviewer claude -- "$PLAN" >"$BATS_TEST_TMPDIR/retry.out" 2>&1 3>&- &
  RP=$!
  assert wait_for 30 test -e "$PAUSE/lock-taken.reached"
  assert [ ! -e "$(run_dir lane-lw-0009)/round-2.status.json" ]
  REX_PAIR_WAIT_TIMEOUT=30 "$CR" wait --run lane-lw-0009 --round 2 -- "$PLAN" >"$BATS_TEST_TMPDIR/w.out" 2>&1 3>&- &
  WP=$!
  sleep 2 # the wait is past its start before the retry goes on
  : >"$PAUSE/lock-taken.go"
  wait "$RP"
  code=0
  wait "$WP" || code=$?
  run cat "$BATS_TEST_TMPDIR/w.out"
  assert_equal "$code" 0
  refute_output --partial 'limit'
  assert_line 'reviewer: claude'
  assert_line 'verdict: SHIP'
}

@test "limit wait: an audit waits too, keeping its base" {
  MOCK_VERDICT=SHIP cr_start lane-lw-0003
  base="$(git -C "$TREPO" rev-parse HEAD)"
  printf 'change\n' >>"$TREPO/file.txt"
  lane_bg none --diff --run lane-lw-0003 --base "$base"
  assert wait_for 30 test -e "$PAUSE/limit-woke.reached"
  : >"$BATS_TEST_TMPDIR/reset"
  : >"$PAUSE/limit-woke.go"
  wait "$BG"
  rd="$(run_dir lane-lw-0003)"
  assert_equal "$(jq -r '.verdict' "$rd/diff-2.status.json")" SHIP
  assert_equal "$(jq -r '.base_commit' "$rd/diff-2.status.json")" "$base"
}

@test "limit wait: a round run during the wait stops the pane without resuming" {
  lane_bg none --start --run lane-lw-0004
  assert wait_for 30 test -e "$PAUSE/limit-woke.reached"
  : >"$BATS_TEST_TMPDIR/reset"
  MOCK_FAIL_UNTIL="$BATS_TEST_TMPDIR/reset" MOCK_FAIL_EVENT="$SOON" cr_round lane-lw-0004
  assert_success
  : >"$PAUSE/limit-woke.go"
  code=0
  wait "$BG" || code=$?
  assert_equal "$code" 1
  run cat "$BATS_TEST_TMPDIR/bg.out"
  assert_output --partial 'another round ran during the limit wait; not resuming.'
  assert [ ! -e "$(run_dir lane-lw-0004)/round-3.status.json" ]
}

@test "limit wait: wait says so when the waiting pane's command ends" {
  lane_bg none --start --run lane-lw-0005
  assert wait_for 30 test -e "$PAUSE/limit-woke.reached"
  kill "$BG"
  wait "$BG" || true
  cr_wait --run lane-lw-0005 --round 1
  assert_failure
  assert_line --partial 'limit: every reviewer is at its usage limit; round 2 runs on codex'
  assert_line 'rex-pair: the limit wait for round 2 stopped (its review pane command ended).'
}

@test "limit wait: none with no reset time, over 12 hours, or after 3 waits" {
  MOCK_VERDICT=HOLD cr_start lane-lw-0006
  REX_PAIR_LANE=1 REX_PAIR_FALLBACK=none MOCK_FAIL_EVENT="usage limit reached" cr_round lane-lw-0006
  assert_failure
  assert_equal "$(status_of lane-lw-0006 'limit_wait.none' round-2)" 'no reset time'
  assert_equal "$(status_of lane-lw-0006 'limit.reset_epoch' round-2)" null
  cr_wait --run lane-lw-0006 --round 2
  assert_failure
  assert_line 'limit: no wait (no reset time)'
  assert_line 'outcome: failed'
  REX_PAIR_LANE=1 REX_PAIR_FALLBACK=none MOCK_FAIL_EVENT="usage limit; try again in 13 hours" cr_round lane-lw-0006
  assert_failure
  assert_equal "$(status_of lane-lw-0006 'limit_wait.none' round-3)" 'over 12 hours'
  jq '.limit_waits = 3' "$(run_dir lane-lw-0006)/run.json" >"$BATS_TEST_TMPDIR/rj" &&
    mv "$BATS_TEST_TMPDIR/rj" "$(run_dir lane-lw-0006)/run.json"
  REX_PAIR_LANE=1 REX_PAIR_FALLBACK=none MOCK_FAIL_EVENT="$SOON" cr_round lane-lw-0006
  assert_failure
  assert_equal "$(status_of lane-lw-0006 'limit_wait.none' round-4)" 'waited 3 times'
  assert [ ! -e "$(run_dir lane-lw-0006)/round-5.status.json" ]
}

@test "limit wait: outside a lane a usage limit never waits" {
  MOCK_VERDICT=HOLD cr_start lane-lw-0007
  REX_PAIR_FALLBACK=none MOCK_FAIL_EVENT="$SOON" cr_round lane-lw-0007
  assert_failure
  assert_equal "$(status_of lane-lw-0007 'limit_wait // "none"' round-2)" none
  assert_equal "$(status_of lane-lw-0007 'limit.reviewer' round-2)" codex
  assert [ ! -e "$(run_dir lane-lw-0007)/round-3.status.json" ]
  # The gate stays shut: a failed round is no SHIP, lane or not.
  REX_PAIR_LANE=1 REX_PAIR_GREENLIGHT=1 cr_check
  assert_equal "$status" 2
}

# ---- The rule ---------------------------------------------------------------------------------

@test "install: the rule has the lanes section after greenlight" {
  cr_install
  md="$HOME/.claude/CLAUDE.md"
  run awk '/^## rex-pair/ { print }' "$md"
  assert_output "## rex-pair plan review
## rex-pair greenlight
## rex-pair lanes"
  # shellcheck disable=SC2016 # literal text in the rule
  for s in 'REX_PAIR_LANE is set' 'hopper lane next "$REX_PAIR_LANE_REPO" --claim --json' \
    'Lane park:' 'never rebase' 'git merge-base HEAD origin/<default branch>' \
    "'$REPO_ROOT/bin/rex-pair' handoff --session" 'limit: no wait'; do
    run grep -F -- "$s" "$md"
    assert_success
  done
}
