#!/usr/bin/env bats
# setup, each @test and teardown share one subshell per test, so BG_PIDS changes are seen.
# shellcheck disable=SC2030,SC2031
# The per-plan lock: atomic acquisition, owner-only release, no automatic reclaim.
# Interleavings are forced with REX_PAIR_TEST_PAUSE hook points, not timing.

load '../helpers'
load '../lib/cr'

setup() {
  cr_setup
  PAUSE="$BATS_TEST_TMPDIR/pause"
  mkdir -p "$PAUSE"
  BG_PIDS=()
}

teardown() {
  local p
  for f in "$PAUSE"/*.reached; do [[ -e "$f" ]] && : >"${f%.reached}.go"; done
  for p in "${BG_PIDS[@]}"; do
    kill "$p" 2>/dev/null
    wait "$p" 2>/dev/null
  done
  return 0
}

start_live() { # starts a process that stays alive (in this shell); sets LIVE
  sleep 120 >/dev/null 2>&1 3>&- &
  LIVE=$!
  BG_PIDS+=("$LIVE")
}

dead_pid() { # a pid that certainly isn't running
  sleep 0 &
  local p=$!
  wait "$p"
  printf '%s' "$p"
}

# Run `review --run` in the background, paused at POINT. Sets BG (pid) and BG_OUT.
paused_round() { # POINT RUN NAME
  BG_OUT="$BATS_TEST_TMPDIR/$3.out"
  REX_PAIR_TEST_PAUSE="$1" REX_PAIR_TEST_PAUSE_DIR="$PAUSE" \
    "$CR" review --run "$2" -- "$PLAN" >"$BG_OUT" 2>&1 3>&- &
  BG=$!
  BG_PIDS+=("$BG")
  wait_for 15 test -e "$PAUSE/$1.reached"
}

@test "a lock held by a live process refuses a second round" {
  cr_start rev-lock-001
  start_live
  holder="$LIVE"
  fake_lock "$holder"
  cr_round rev-lock-001
  assert_equal "$status" 2
  assert_output --partial "another rex-pair (pid $holder)"
  assert_equal "$(lock_holder)" "$holder"
}

@test "a lock left by a dead process fails closed; stop clears it; then the round runs" {
  cr_start rev-stale-01
  gone="$(dead_pid)"
  fake_lock "$gone"

  cr_round rev-stale-01
  assert_equal "$status" 2
  assert_output --partial "stale lock"
  assert_output --partial "pid $gone"
  assert_output --partial ' stop -- '
  assert_equal "$(lock_holder)" "$gone" # untouched

  cr_stop
  assert_success
  assert [ ! -L "$(plan_dir)/lock" ]

  MOCK_VERDICT=SHIP cr_round rev-stale-01
  assert_success
}

@test "stop refuses to clear a lock held by a live process" {
  cr_start rev-stop-live
  start_live
  holder="$LIVE"
  fake_lock "$holder"
  cr_stop
  assert_equal "$status" 2
  assert_output --partial "held by a running process (pid $holder)"
  assert_equal "$(lock_holder)" "$holder"
}

@test "while one round holds the lock, a contender is refused" {
  cr_start rev-contend-1
  paused_round lock-taken rev-contend-1 a
  owner="$(lock_holder)"
  assert_equal "$owner" "$BG"

  cr_round rev-contend-1
  assert_equal "$status" 2
  assert_output --partial "another rex-pair (pid $BG)"
  assert_equal "$(lock_holder)" "$BG"

  : >"$PAUSE/lock-taken.go"
  wait "$BG"
  assert [ ! -L "$(plan_dir)/lock" ] # released by its owner
}

@test "a process never removes a lock it doesn't own" {
  cr_start rev-notmine-1
  start_live
  holder="$LIVE"
  fake_lock "$holder"
  # A round that fails to get the lock exits through its cleanup path; the lock stays.
  cr_round rev-notmine-1
  assert_equal "$status" 2
  assert_equal "$(lock_holder)" "$holder"
}

@test "the reclaim race: B sees a dead owner, A takes over, B resumes, C tries: one owner, ever" {
  # The interleaving from review R2-1. With no automatic reclaim, B can only refuse.
  cr_start rev-race-0001
  gone="$(dead_pid)"
  fake_lock "$gone"

  # B reads the dead owner and pauses right there.
  paused_round lock-busy rev-race-0001 b
  b_pid="$BG"
  b_out="$BG_OUT"

  # The operator clears the stale lock; A takes it and pauses holding it.
  cr_stop
  assert_success
  rm -f "$PAUSE/lock-busy.reached"
  paused_round lock-taken rev-race-0001 a
  a_pid="$BG"
  assert_equal "$(lock_holder)" "$a_pid"

  # B resumes: it must not take, move or delete A's lock.
  : >"$PAUSE/lock-busy.go"
  wait "$b_pid" || true
  run cat "$b_out"
  assert_output --partial 'stale lock'
  assert_equal "$(lock_holder)" "$a_pid"

  # C tries while A holds it.
  cr_round rev-race-0001
  assert_equal "$status" 2
  assert_output --partial "pid $a_pid"
  assert_equal "$(lock_holder)" "$a_pid"

  : >"$PAUSE/lock-taken.go"
  wait "$a_pid"
  assert [ ! -L "$(plan_dir)/lock" ]
}

# ---- Process identity (pids get reused after crashes and reboots) ---------------------------

@test "a lock naming a live but different process (reused pid) counts as stale" {
  needs_proc_info
  cr_start rev-reuse-001
  start_live
  fake_lock "$LIVE@Mon Jan 1 00:00:00 2001" # right pid, wrong start time
  cr_round rev-reuse-001
  assert_equal "$status" 2
  assert_output --partial 'stale lock'
  cr_stop
  assert_success
  assert [ ! -L "$(plan_dir)/lock" ]
  run kill -0 "$LIVE" # the unrelated process was never signalled
  assert_success
}

@test "a 'running' round whose runner pid now belongs to another process is abandoned, and that process is left alone" {
  needs_proc_info
  cr_start rev-reuse-002
  start_live
  s="$(run_dir rev-reuse-002)/round-2.status.json"
  jq -n --arg id "$LIVE@Mon Jan 1 00:00:00 2001" --argjson pid "$LIVE" \
    '{round: 2, outcome: "running", runner_pid: $pid, runner_id: $id, pgid: $pid,
      pgid_start: "Mon Jan 1 00:00:00 2001", plan_sha: "x"}' >"$s"
  MOCK_VERDICT=SHIP cr_round rev-reuse-002
  assert_success
  assert_equal "$(jq -r .outcome "$s")" abandoned
  run kill -0 "$LIVE"
  assert_success
}

@test "stop refuses while a review is really running, and stop --force ends it" {
  cr_start rev-force-001
  started="$BATS_TEST_TMPDIR/started"
  release="$BATS_TEST_TMPDIR/release"
  MOCK_STARTED="$started" MOCK_RELEASE="$release" cr_round_bg round rev-force-001
  BG_PIDS+=("$CR_BG_PID")
  assert wait_for 15 test -f "$started"

  cr_stop
  assert_equal "$status" 2
  assert_output --partial 'round-2 is running'
  assert_output --partial 'stop --force'
  run kill -0 "$CR_BG_PID"
  assert_success

  run "$CR" stop --force -- "$PLAN"
  assert_success
  assert wait_for 15 bash -c "! kill -0 $CR_BG_PID 2>/dev/null"
  assert [ ! -L "$(plan_dir)/lock" ]
  run status_of rev-force-001 outcome round-2
  refute_output running
}

@test "stop never removes a lock that changed hands while it was deciding" {
  cr_start rev-stoprace1
  gone="$(dead_pid)"
  fake_lock "$gone"
  REX_PAIR_TEST_PAUSE=stop-before-clear REX_PAIR_TEST_PAUSE_DIR="$PAUSE" \
    "$CR" stop -- "$PLAN" >"$BATS_TEST_TMPDIR/stop.out" 2>&1 3>&- &
  stopper=$!
  BG_PIDS+=("$stopper")
  assert wait_for 15 test -e "$PAUSE/stop-before-clear.reached"

  # Meanwhile the lock is cleared and taken by a live process (as another stop + a
  # new round would do).
  start_live
  rm "$(plan_dir)/lock"
  fake_lock "$LIVE"
  : >"$PAUSE/stop-before-clear.go"
  wait "$stopper" || true

  run cat "$BATS_TEST_TMPDIR/stop.out"
  assert_output --partial 'changed while stopping'
  assert_equal "$(lock_holder)" "$LIVE"
}

@test "a different TZ or locale doesn't make a live review look dead" {
  cr_start rev-tz-00001
  started="$BATS_TEST_TMPDIR/started"
  release="$BATS_TEST_TMPDIR/release"
  MOCK_STARTED="$started" MOCK_RELEASE="$release" cr_round_bg round rev-tz-00001
  BG_PIDS+=("$CR_BG_PID")
  assert wait_for 15 test -f "$started"

  for tz in UTC0 Asia/Tokyo America/Los_Angeles; do
    run env TZ="$tz" LC_ALL=C "$CR" stop -- "$PLAN"
    assert_equal "$status" 2
    assert_output --partial 'is running'
    run env TZ="$tz" "$CR" review --run rev-tz-00001 -- "$PLAN"
    assert_equal "$status" 2
    assert_output --partial 'another rex-pair'
  done
  run kill -0 "$CR_BG_PID"
  assert_success
  : >"$release"
  wait "$CR_BG_PID"
}

@test "a pid that is running but whose start time can't be read counts as alive (fail closed)" {
  # shellcheck source=../../lib/rex-pair/common.sh
  . "$REPO_ROOT/lib/rex-pair/common.sh"
  # shellcheck source=../../lib/rex-pair/proc.sh
  . "$REPO_ROOT/lib/rex-pair/proc.sh"
  # shellcheck disable=SC2329 # overrides proc.sh's proc_start, called by id_alive
  proc_start() { :; } # unreadable
  run id_alive "$$@some start time"
  assert_success
}

@test "a reviewer group from before the last boot is never signalled" {
  # shellcheck source=../../lib/rex-pair/common.sh
  . "$REPO_ROOT/lib/rex-pair/common.sh"
  # shellcheck source=../../lib/rex-pair/proc.sh
  . "$REPO_ROOT/lib/rex-pair/proc.sh"
  start_live
  pre="$BATS_TEST_TMPDIR/round-1"
  jq -n --argjson g "$LIVE" '{outcome: "running", pgid: $g, pgid_start: null}' >"$pre.status.json"
  : >"$pre.launched"
  # shellcheck disable=SC2329 # overrides proc.sh's boot_time, called by round_group_alive
  boot_time() { date +%s; }
  touch -t 200001010000 "$pre.launched" # launched long before "boot"
  run round_group_alive "$pre"
  assert_failure
  stop_round_group "$pre"
  run kill -0 "$LIVE"
  assert_success
}
