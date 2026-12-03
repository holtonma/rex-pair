#!/usr/bin/env bats
# The ExitPlanMode gate: exit 0 lets the plan through, exit 2 blocks it (with the reason
# on stderr). It must fail closed in every state that isn't an approved, unchanged plan.

load '../helpers'
load '../lib/cr'

bats_require_minimum_version 1.5.0

setup() { cr_setup; }

hook_json() { jq -n --arg p "$1" '{tool_name: "ExitPlanMode", tool_input: {planFilePath: $p}}'; }

# ---- Blocks --------------------------------------------------------------------------

@test "blocks when the plan has never been reviewed" {
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'no review of this plan yet'
  assert_output --partial "--start --run"
}

@test "blocks when the plan file doesn't exist" {
  cr_check "$PLANS/missing.md"
  assert_equal "$status" 2
  assert_output --partial 'plan file is missing'
}

@test "blocks when run.json can't be read" {
  fake_round r-unreadable 1 ok SHIP
  printf 'not json' >"$(run_dir r-unreadable)/run.json"
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'cannot be read'
}

@test "blocks when the review has no rounds yet" {
  fake_round r-norounds 1 ok SHIP
  rm "$(run_dir r-norounds)/round-1.status.json"
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'no rounds yet'
}

@test "blocks while the latest round is running" {
  fake_round r-running 1 running ''
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'still running'
}

@test "blocks when the latest round ended <outcome>, and shows its stderr" {
  for outcome in failed timeout abandoned invalid; do
    fake_round "r-$outcome" 1 "$outcome" ''
    cr_check
    assert_equal "$status" 2
    assert_output --partial "ended $outcome"
    assert_output --partial 'boom'
  done
}

@test "blocks on HOLD" {
  fake_round r-hold 1 ok HOLD
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'VERDICT: HOLD'
}

@test "blocks when the plan changed after SHIP" {
  fake_round r-changed 1 ok SHIP
  printf 'edited after SHIP\n' >>"$PLAN"
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'plan changed after round 1'
}

@test "an earlier SHIP doesn't count once a later round says HOLD" {
  fake_round r-later 1 ok SHIP
  fake_round r-later 2 ok HOLD
  cr_check
  assert_equal "$status" 2
}

@test "a failed latest round blocks even after four completed rounds" {
  for n in 1 2 3 4; do fake_round r-fail5 "$n" ok HOLD; done
  fake_round r-fail5 5 failed ''
  cr_check
  assert_equal "$status" 2
}

@test "four completed rounds don't open the gate if the plan changed since" {
  for n in 1 2 3 4; do fake_round r-4changed "$n" ok HOLD; done
  printf 'edited\n' >>"$PLAN"
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'plan changed'
}

@test "only the current review counts, not an older one that said SHIP" {
  fake_round r-old 1 ok SHIP
  fake_round r-new 1 ok HOLD
  cr_check
  assert_equal "$status" 2
}

# ---- Opens ---------------------------------------------------------------------------

@test "opens on SHIP for the exact plan text" {
  fake_round r-ship 1 ok SHIP
  cr_check
  assert_success
}

@test "opens after four completed rounds, so the disagreement goes to the user" {
  for n in 1 2 3; do fake_round r-four "$n" ok HOLD; done
  cr_check
  assert_equal "$status" 2
  fake_round r-four 4 ok HOLD
  cr_check
  assert_success
}

@test "skip opens the gate for the plan's current text only" {
  fake_round r-skip 1 ok HOLD
  cr_skip
  assert_success
  cr_check
  assert_success
  printf 'edited\n' >>"$PLAN"
  cr_check
  assert_equal "$status" 2
}

@test "skip with no review lets the plan's exact text through, until it is edited" {
  cr_skip
  assert_success
  assert [ -f "$(plan_dir)/skip-$(plan_sha)" ]
  cr_check
  assert_success
  cr_check_hook "$(hook_json "$PLAN")"
  assert_success
  run "$CR" check --dry-run -- "$PLAN"
  assert_success
  assert_output --partial 'if edited: blocked'
  printf 'edited\n' >>"$PLAN"
  cr_check
  assert_equal "$status" 2
}

@test "a skip from before any review doesn't outlive a review started later" {
  cr_skip
  assert_success
  fake_round r-later 1 ok HOLD # a review of the same text, started after the skip
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'VERDICT: HOLD'
}

@test "review --start removes a skip from before any review, so lost state can't revive it" {
  cr_skip
  assert [ -f "$(plan_dir)/skip-$(plan_sha)" ]
  cr_start r-revive
  assert_success
  assert [ ! -e "$(plan_dir)/skip-$(plan_sha)" ]
  rm -rf "$(plan_dir)/runs" "$(plan_dir)/current" # state lost by hand
  cr_check
  assert_equal "$status" 2
}

# ---- The hook entry point --------------------------------------------------------------

@test "check-hook reads the plan path from the hook JSON" {
  fake_round r-hook 1 ok SHIP
  cr_check_hook "$(hook_json "$PLAN")"
  assert_success
  fake_round r-hook 2 ok HOLD
  cr_check_hook "$(hook_json "$PLAN")"
  assert_equal "$status" 2
}

@test "check-hook blocks when the hook JSON has no plan path" {
  cr_check_hook '{"tool_name":"ExitPlanMode","tool_input":{}}'
  assert_equal "$status" 2
  assert_output --partial "doesn't give the hook the plan path"
}

@test "check-hook blocks on garbage input" {
  cr_check_hook 'not json at all'
  assert_equal "$status" 2
}

# ---- Claude never sees `skip`; the user gets it as a hook systemMessage ------------------

# Put the plan in block case $1. Every case is reached after the plan resolves.
block_case() {
  case "$1" in
    noreview) ;;
    badrun)
      fake_round r-badrun 1 ok SHIP
      printf 'not json' >"$(run_dir r-badrun)/run.json"
      ;;
    norounds)
      fake_round r-norounds 1 ok SHIP
      rm "$(run_dir r-norounds)/round-1.status.json"
      ;;
    badstatus)
      fake_round r-badstatus 1 ok SHIP
      printf 'not json' >"$(run_dir r-badstatus)/round-1.status.json"
      ;;
    hold) fake_round r-hold 1 ok HOLD ;;
    changed)
      fake_round r-changed 1 ok SHIP
      printf 'edited\n' >>"$PLAN"
      ;;
    running) fake_round r-running 1 running '' ;;
    failed) fake_round r-failed 1 failed '' ;;
  esac
}
BLOCK_CASES="noreview badrun norounds badstatus hold changed running failed"
reset_case() { # back to a fresh plan with no reviews
  rm -rf "$(plan_dir)"
  printf '# Plan\n\nDo the thing.\n' >"$PLAN"
}

@test "check-hook: no block reason mentions skip; the user gets the skip command on stdout" {
  for c in $BLOCK_CASES; do
    reset_case
    block_case "$c"
    run --separate-stderr "$CR" check-hook <<<"$(hook_json "$PLAN")"
    assert_equal "$c:$status" "$c:2"
    [[ "$stderr" != *skip* ]] || fail "$c: the reason Claude sees mentions skip: $stderr"
    [[ -n "$stderr" ]] || fail "$c: no reason on stderr"
    assert_equal "$c:$(printf '%s\n' "$output" | wc -l | tr -d ' ')" "$c:1"
    msg="$(printf '%s' "$output" | jq -r .systemMessage)"
    [[ "$msg" == *"skip -- '$PLAN'"* ]] || fail "$c: no skip command in: $msg"
    [[ "$msg" == *"in a terminal"* ]] || fail "$c: hint doesn't say to use a terminal: $msg"
  done
}

@test "plain check never mentions skip, on stdout or stderr" {
  for c in $BLOCK_CASES; do
    reset_case
    block_case "$c"
    run "$CR" check -- "$PLAN"
    assert_equal "$c:$status" "$c:2"
    [[ "$output" != *skip* ]] || fail "$c: check mentions skip: $output"
  done
}

@test "check-hook: no hint while the plan isn't known (no path, bad JSON, missing file)" {
  for input in '{"tool_name":"ExitPlanMode","tool_input":{}}' 'not json' \
    "$(hook_json "$PLANS/does-not-exist.md")"; do
    run --separate-stderr "$CR" check-hook <<<"$input"
    assert_equal "$status" 2
    assert_equal "$output" ''
    [[ "$stderr" != *skip* ]] || fail "reason mentions skip: $stderr"
  done
}

@test "check-hook: the open paths print nothing" {
  fake_round r-open 1 ok SHIP
  run --separate-stderr "$CR" check-hook <<<"$(hook_json "$PLAN")"
  assert_success
  assert_equal "$output" ''
  assert_equal "$stderr" ''
  fake_round r-open 2 ok HOLD
  cr_skip
  run --separate-stderr "$CR" check-hook <<<"$(hook_json "$PLAN")"
  assert_success
  assert_equal "$output" ''
}

# ---- check --dry-run -------------------------------------------------------------------

snapshot() { # the plan's hash, plus every path in its review folder with size and mtime
  sha256 <"$PLAN"
  find "$(plan_dir)" | sort | while IFS= read -r f; do
    stat -f '%N %z %m' "$f" 2>/dev/null || stat -c '%n %s %Y' "$f"
  done
}

@test "dry-run on an approved plan: open as it is, blocked if edited, and nothing changes" {
  fake_round r-dry 1 ok HOLD
  fake_round r-dry 2 ok HOLD
  fake_round r-dry 3 ok SHIP
  before="$(snapshot)"
  run "$CR" check --dry-run -- "$PLAN"
  assert_success
  assert_line '  as it is:  open'
  assert_line --partial '  if edited: blocked: rex-pair review: the plan changed after round 3'
  assert_equal "$(snapshot)" "$before"
}

@test "dry-run: HOLD and no review block both ways (exit 2); a skip opens only as it is" {
  run "$CR" check --dry-run -- "$PLAN"
  assert_equal "$status" 2
  assert_line --partial '  as it is:  blocked: rex-pair review: no review of this plan yet'
  assert_line --partial '  if edited: blocked'

  fake_round r-dryhold 1 ok HOLD
  run "$CR" check --dry-run -- "$PLAN"
  assert_equal "$status" 2
  assert_line --partial '  as it is:  blocked: rex-pair review: round 1 says VERDICT: HOLD'
  assert_line --partial '  if edited: blocked: rex-pair review: the plan changed'

  cr_skip
  run "$CR" check --dry-run -- "$PLAN"
  assert_success
  assert_line '  as it is:  open'
  assert_line --partial '  if edited: blocked'
}

@test "dry-run: a plan let through after 4 rounds still relocks if edited" {
  for n in 1 2 3 4; do fake_round r-dry4 "$n" ok HOLD; done
  run "$CR" check --dry-run -- "$PLAN"
  assert_success
  assert_line '  as it is:  open'
  assert_line --partial '  if edited: blocked'
}

@test "GATE_SIMULATE_EDIT in the environment changes nothing" {
  fake_round r-env 1 ok SHIP
  GATE_SIMULATE_EDIT=1 GATE_HOOK=1 GATE_PLAN=/x cr_check
  assert_success
  GATE_SIMULATE_EDIT=1 cr_check_hook "$(hook_json "$PLAN")"
  assert_success
}
