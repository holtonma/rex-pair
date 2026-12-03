#!/usr/bin/env bats
# rex-pair wait: blocks until one exact round or audit finishes, and returns early when it
# can't (the review command failed before starting it, or its runner died).

load '../helpers'
load '../lib/cr'

setup() { cr_setup; }

teardown() {
  # Don't leave a paused mock reviewer behind.
  [ -n "${PGID:-}" ] && kill -KILL -- "-$PGID" 2>/dev/null
  return 0
}

cr_wait() { run "$CR" wait "$@" -- "$PLAN"; }
dead() { ! kill -0 "$1" 2>/dev/null; }

@test "wait: a finished SHIP round prints outcome, verdict and paths, and exits 0" {
  MOCK_VERDICT=SHIP cr_start rev-wait-0001
  cr_wait --run rev-wait-0001 --round 1
  assert_success
  assert_line 'outcome: ok'
  assert_line 'verdict: SHIP'
  assert_line "status: $(run_dir rev-wait-0001)/round-1.status.json"
  assert_line "review: $(run_dir rev-wait-0001)/round-1.review.md"
}

@test "wait: a HOLD is still a completed round (exit 0)" {
  MOCK_VERDICT=HOLD cr_start rev-wait-0002
  cr_wait --run rev-wait-0002 --round 1
  assert_success
  assert_line 'verdict: HOLD'
}

@test "wait: waits while the round runs, then reports it" {
  started="$BATS_TEST_TMPDIR/started" release="$BATS_TEST_TMPDIR/release"
  MOCK_VERDICT=SHIP MOCK_STARTED="$started" MOCK_RELEASE="$release" cr_round_bg start rev-wait-0003
  assert wait_for 15 test -f "$started"
  "$CR" wait --run rev-wait-0003 --round 1 -- "$PLAN" >"$BATS_TEST_TMPDIR/w.out" 2>&1 3>&- &
  wpid=$!
  sleep 1
  assert [ ! -s "$BATS_TEST_TMPDIR/w.out" ] # still waiting
  : >"$release"
  wait "$wpid"
  run cat "$BATS_TEST_TMPDIR/w.out"
  assert_line 'verdict: SHIP'
}

@test "wait: a failed round exits 1 and shows the reviewer's error" {
  MOCK_FAIL_EVENT="usage limit reached" cr_start rev-wait-0004
  cr_wait --run rev-wait-0004 --round 1
  assert_failure 1
  assert_line 'outcome: failed'
  assert_output --partial 'usage limit reached'
}

@test "wait: never falls back to an earlier round" {
  MOCK_VERDICT=SHIP cr_start rev-wait-0005
  cr_wait --run rev-wait-0005 --round 2 --timeout 2
  assert_failure 124
  assert_output --partial 'gave up after 2 s'
  refute_output --partial 'SHIP'
}

@test "wait: a review command that fails before its round starts ends the wait early" {
  unset REX_PAIR_REPO
  cr_start rev-wait-0006
  assert_failure
  SECONDS=0
  cr_wait --run rev-wait-0006 --round 1 --timeout 60
  assert_failure 1
  assert_output --partial 'round-1 did not start'
  assert_output --partial 'REX_PAIR_REPO is not set'
  assert [ "$SECONDS" -lt 20 ]
}

@test "wait: a later round that fails to start (reviewer CLI gone) ends the wait early" {
  MOCK_VERDICT=HOLD cr_start rev-wait-0007
  REX_PAIR_CODEX_BIN=/nonexistent/codex cr_round rev-wait-0007
  assert_failure
  cr_wait --run rev-wait-0007 --round 2 --timeout 60
  assert_failure 1
  assert_output --partial 'round-2 did not start'
  assert_output --partial 'codex is not on PATH'
}

@test "wait: a command turned away by a live lock holder is not reported as a failed start" {
  sleep 300 3>&- &
  holder=$!
  fake_lock "$holder"
  cr_start rev-wait-0008
  assert_failure
  assert_output --partial 'another rex-pair'
  cr_wait --run rev-wait-0008 --round 1 --timeout 4
  kill "$holder"
  assert_failure 124
}

@test "wait: a retry clears an earlier failed start" {
  unset REX_PAIR_REPO
  cr_start rev-wait-0009
  assert_failure
  export REX_PAIR_REPO="$TREPO"
  MOCK_VERDICT=SHIP cr_start rev-wait-0010
  assert_success
  assert [ ! -e "$(plan_dir)/last-attempt.json" ]
}

@test "wait: a runner killed mid-round ends the wait with the stop command" {
  started="$BATS_TEST_TMPDIR/started"
  MOCK_SLEEP=120 MOCK_STARTED="$started" cr_round_bg start rev-wait-0011
  assert wait_for 15 test -f "$started"
  rd="$(run_dir rev-wait-0011)"
  assert wait_for 15 test "$(jq -r '.pgid // empty' "$rd/round-1.status.json" 2>/dev/null)" != ""
  PGID="$(jq -r .pgid "$rd/round-1.status.json")"
  kill -9 "$CR_BG_PID"
  assert wait_for 15 dead "$CR_BG_PID"
  cr_wait --run rev-wait-0011 --round 1 --timeout 30
  assert_failure 1
  assert_output --partial 'runner is gone'
  assert_output --partial ' stop -- '
}

@test "wait: audits are waited for with --audit" {
  MOCK_VERDICT=SHIP cr_start rev-wait-0012
  printf 'more\n' >>"$TREPO/file.txt"
  MOCK_VERDICT=SHIP cr_diff rev-wait-0012
  cr_wait --run rev-wait-0012 --audit 1
  assert_success
  assert_line "review: $(run_dir rev-wait-0012)/diff-1.review.md"
}

@test "wait: needs one exact round or audit number" {
  cr_wait --run rev-wait-0013
  assert_failure
  assert_output --partial 'needs --round N or --audit N'
  cr_wait --run rev-wait-0013 --round 1 --audit 1
  assert_failure
  assert_output --partial 'not both'
  for bad in 0 01 x -1 ''; do
    cr_wait --run rev-wait-0013 --round "$bad"
    assert_failure
  done
  cr_wait --run BAD --round 1
  assert_failure
  assert_output --partial 'review ID'
}

# ---- next, and retries (audit 4) --------------------------------------------------------

@test "next: 1 for a new review, then counts every round and audit, failed ones included" {
  run "$CR" next --run rev-next-0001 --round -- "$PLAN"
  assert_output 1
  MOCK_VERDICT=HOLD cr_start rev-next-0001
  MOCK_EXIT=1 cr_round rev-next-0001
  assert_failure
  run "$CR" next --run rev-next-0001 --round -- "$PLAN"
  assert_output 3
  run "$CR" next --run rev-next-0001 --audit -- "$PLAN"
  assert_output 1
}

@test "wait: a retry after a failed round is waited for by the number next gives, not the failed one" {
  MOCK_VERDICT=HOLD cr_start rev-retry-001
  MOCK_FAIL_EVENT="usage limit" cr_round rev-retry-001
  assert_failure
  run "$CR" next --run rev-retry-001 --round -- "$PLAN"
  assert_output 3
  MOCK_VERDICT=SHIP cr_round rev-retry-001
  cr_wait --run rev-retry-001 --round 3
  assert_success
  assert_line 'verdict: SHIP'
}

@test "wait: an old failed start at the same number is ignored" {
  mkdir -p "$(plan_dir)"
  jq -n --argjson e "$(($(date +%s) - 300))" \
    '{run: "rev-old-00001", kind: "round", n: 1, at_epoch: $e, outcome: "failed", error: "old news"}' \
    >"$(plan_dir)/last-attempt.json"
  cr_wait --run rev-old-00001 --round 1 --timeout 4
  assert_failure 124
  refute_output --partial 'old news'
}

@test "wait: --start with an ID that's already used is round 1 failing, not the old review's result" {
  MOCK_VERDICT=SHIP cr_start rev-used-0001
  assert_success
  MOCK_VERDICT=SHIP cr_start rev-used-0001
  assert_failure
  assert_output --partial 'already used'
  cr_wait --run rev-used-0001 --round 1 --timeout 30
  assert_failure 1
  assert_output --partial 'round-1 did not start'
  refute_output --partial 'verdict: SHIP'
}
