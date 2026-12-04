#!/usr/bin/env bats
# rex-pair status: one line (or JSON record) per plan's current review, with the latest
# round or audit and the gate's own decision. Read-only.

load '../helpers'
load '../lib/cr'

setup() { cr_setup; }

teardown() {
  [ -n "${RELEASE:-}" ] && : >"$RELEASE"
  [ -n "${CR_BG_PID:-}" ] && wait "$CR_BG_PID" 2>/dev/null
  return 0
}

cr_status() { run "$CR" status "$@"; }
pname() { basename "$PLAN"; }

# Every file under the plans folder with its content checksum, to prove nothing changed.
snapshot() {
  find "$PLANS" \( -type f -o -type l \) | LC_ALL=C sort | while IFS= read -r f; do
    if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"; else printf '%s %s\n' "$f" "$(cksum <"$f")"; fi
  done
}

@test "status: no reviews says so and exits 0; --json is []" {
  cr_status
  assert_success
  assert_output 'rex-pair: no reviews yet.'
  cr_status --json
  assert_success
  assert_equal "$(printf '%s' "$output" | jq -c .)" '[]'
}

@test "status: a SHIP round shows plan, exact RUN, reviewer, verdict, age and an open gate" {
  MOCK_VERDICT=SHIP cr_start rev-stat-0001
  cr_status
  assert_success
  assert_output --regexp "^$(pname)  rev-stat-0001  codex  round 1 SHIP  [0-9]+[smhd] ago  gate: open$"
  cr_status --json
  assert_success
  assert_equal "$(printf '%s' "$output" | jq -r '.[0].run')" rev-stat-0001
  assert_equal "$(printf '%s' "$output" | jq -r '.[0].item.verdict')" SHIP
  assert_equal "$(printf '%s' "$output" | jq -r '.[0].gate')" open
  assert_equal "$(printf '%s' "$output" | jq -r '.[0].plan')" "$PLAN"
}

@test "status: a HOLD round blocks, and the JSON gives the gate's reason" {
  MOCK_VERDICT=HOLD cr_start rev-stat-0002
  cr_status
  assert_output --partial 'round 1 HOLD'
  assert_output --partial 'gate: blocked'
  cr_status --json
  assert_equal "$(printf '%s' "$output" | jq -r '.[0].gate_reason | test("HOLD")')" true
}

@test "status: after a diff audit, the audit is the latest item" {
  MOCK_VERDICT=SHIP cr_start rev-stat-0003
  MOCK_VERDICT=SHIP cr_diff rev-stat-0003
  assert_success
  cr_status
  assert_output --partial 'audit 1 SHIP'
  assert_output --partial 'gate: open'
}

@test "status: a running round shows its elapsed time; a dead runner says to stop" {
  started="$BATS_TEST_TMPDIR/started" RELEASE="$BATS_TEST_TMPDIR/release"
  MOCK_VERDICT=SHIP MOCK_STARTED="$started" MOCK_RELEASE="$RELEASE" cr_round_bg start rev-stat-0004
  assert wait_for 15 test -f "$started"
  cr_status
  assert_success
  assert_output --regexp 'round 1 running [0-9]+[smhd]  gate: blocked$'
  cr_status --json
  assert_equal "$(printf '%s' "$output" | jq -r '.[0].item.runner_alive')" true
  : >"$RELEASE"
  wait "$CR_BG_PID"
  CR_BG_PID=""

  # The same round marked running by a runner that is gone.
  sleep 0 &
  gone=$!
  wait "$gone"
  s="$(run_dir rev-stat-0004)/round-1.status.json"
  jq --arg id "$gone@x" '.outcome = "running" | .finished_at = null | .runner_id = $id' "$s" >"$s.new"
  mv "$s.new" "$s"
  cr_status
  assert_output --partial 'round 1 running (runner gone: rex-pair stop)'
  cr_status --json
  assert_equal "$(printf '%s' "$output" | jq -r '.[0].item.runner_alive')" false
}

@test "status: a plan edited after SHIP shows the gate blocked, as check does" {
  MOCK_VERDICT=SHIP cr_start rev-stat-0005
  printf 'edited\n' >>"$PLAN"
  cr_check
  assert_failure
  cr_status
  assert_output --partial 'round 1 SHIP'
  assert_output --partial 'gate: blocked'
}

@test "status: newest first, --limit, -- PLAN, and exit 1 for a plan with no review" {
  MOCK_VERDICT=SHIP cr_start rev-stat-0006
  touch -t 202001010000 "$(run_dir rev-stat-0006)"/*.json
  plan2="$PLANS/second-plan.md"
  printf '# Two\n' >"$plan2"
  MOCK_VERDICT=HOLD cr_start rev-stat-0007 "$plan2"
  cr_status
  assert_success
  assert_line --index 0 --partial 'second-plan.md  rev-stat-0007'
  assert_line --index 1 --partial "$(pname)  rev-stat-0006"
  cr_status --limit 1
  assert_output --partial 'rev-stat-0007'
  refute_output --partial 'rev-stat-0006'
  cr_status -- "$PLAN"
  assert_success
  assert_output --partial 'rev-stat-0006'
  refute_output --partial 'rev-stat-0007'
  plan3="$PLANS/third-plan.md"
  printf '# Three\n' >"$plan3"
  cr_status -- "$plan3"
  assert_equal "$status" 1
  assert_output --partial 'no review of this plan yet'
}

@test "status: a failed or timed-out round never shows as its parsed verdict" {
  MOCK_VERDICT=SHIP MOCK_EXIT=1 cr_start rev-stat-0008
  assert_equal "$(status_of rev-stat-0008 verdict round-1)" SHIP
  cr_status
  assert_output --partial 'round 1 failed (said SHIP)'
  refute_output --partial 'round 1 SHIP'

  # An audit that failed after an approved plan: the gate is open, the audit still failed.
  MOCK_VERDICT=SHIP cr_round rev-stat-0008
  MOCK_VERDICT=SHIP MOCK_EXIT=1 cr_diff rev-stat-0008
  cr_status
  assert_output --partial 'audit 1 failed (said SHIP)'
  assert_output --partial 'gate: open'

  REX_PAIR_TIMEOUT=2 MOCK_SLEEP=60 cr_round rev-stat-0008
  cr_status
  assert_output --regexp 'round 3 timeout'
}

@test "status: reads only: nothing under the plans folder changes, and no lock appears" {
  MOCK_VERDICT=HOLD cr_start rev-stat-0009
  before="$(snapshot)"
  cr_status
  assert_success
  cr_status --json
  assert_success
  cr_status -- "$PLAN"
  assert_success
  assert_equal "$(snapshot)" "$before"
  assert [ ! -e "$(plan_dir)/lock" ]
}

@test "status: control characters in a plan name don't reach the terminal; JSON keeps them" {
  esc="$PLANS/esc$(printf '\033')[31mred.md"
  printf '# Esc\n' >"$esc"
  MOCK_VERDICT=SHIP cr_start rev-stat-0010 "$esc"
  cr_status
  assert_success
  assert_output --partial 'esc[31mred.md  rev-stat-0010'
  [[ "$output" != *$'\033'* ]] || fail "an escape character reached the output"
  cr_status --json
  assert_equal "$(printf '%s' "$output" | jq -r '.[0].plan_name')" "esc$(printf '\033')[31mred.md"
}

@test "status: an unreadable status file shows as unreadable; other reviews still show" {
  MOCK_VERDICT=SHIP cr_start rev-stat-0011
  printf 'not json' >"$(run_dir rev-stat-0011)/round-1.status.json"
  plan2="$PLANS/second-plan.md"
  printf '# Two\n' >"$plan2"
  MOCK_VERDICT=SHIP cr_start rev-stat-0012 "$plan2"
  cr_status
  assert_success
  assert_output --partial 'rev-stat-0011  codex  round 1 unreadable'
  assert_output --partial 'rev-stat-0012  codex  round 1 SHIP'
}

@test "status: bad usage exits 2 with a message" {
  for args in '--limit 0' '--limit x' '--limit' '--bogus'; do
    # shellcheck disable=SC2086 # split on purpose
    cr_status $args
    assert_equal "$status" 2
    assert_output --partial 'rex-pair:'
  done
}
