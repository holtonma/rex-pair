#!/usr/bin/env bats
# The ExitPlanMode gate: exit 0 lets the plan through, exit 2 blocks it (with the reason
# on stderr). It must fail closed in every state that isn't an approved, unchanged plan.

load '../helpers'
load '../lib/cr'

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

@test "skip refuses when no review was started" {
  cr_skip
  assert_failure
  assert_output --partial 'no review of this plan to skip'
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
