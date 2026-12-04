#!/usr/bin/env bats
# Process identity helpers in lib/rex-pair/proc.sh, tested against the real system where
# possible (no stubs), so a parsing bug on one platform can't hide behind a fake.

load '../helpers'

setup() {
  # shellcheck source=../../lib/rex-pair/common.sh
  . "$REPO_ROOT/lib/rex-pair/common.sh"
  # shellcheck source=../../lib/rex-pair/proc.sh
  . "$REPO_ROOT/lib/rex-pair/proc.sh"
}

@test "parse_boottime reads the seconds, not the usec, from a macOS kern.boottime line" {
  run parse_boottime <<<'{ sec = 1795442358, usec = 972754 } Mon Nov 23 08:59:18 2026'
  assert_output 1795442358
  run parse_boottime <<<'{ sec = 1795442358, usec = 0 }'
  assert_output 1795442358
  run parse_boottime <<<'garbage'
  assert_output ''
}

@test "the real boot_time is a plausible epoch time in the past" {
  needs_proc_info
  run boot_time
  assert_success
  now="$(date +%s)"
  [[ "$output" =~ ^[0-9]+$ ]] || fail "boot_time gave '$output'"
  ((output > 1000000000)) || fail "boot_time $output is not an epoch time (usec parsed?)"
  ((output <= now)) || fail "boot_time $output is in the future"
}

@test "the real proc_start is stable for a process, across calls and across TZ and locale" {
  needs_proc_info
  sleep 30 &
  a=$!
  first="$(proc_start "$a")"
  assert [ -n "$first" ]
  run proc_start "$a"
  assert_output "$first"
  # shellcheck disable=SC2016 # expanded by the inner bash, from its arguments
  run env TZ=Asia/Tokyo LC_ALL=C bash -c '. "$1/lib/rex-pair/common.sh"; . "$1/lib/rex-pair/proc.sh"; proc_start "$2"' _ "$REPO_ROOT" "$a"
  assert_output "$first"
  kill "$a"
  wait "$a" 2>/dev/null || true
}

@test "id_alive: right start alive, wrong start dead, dead pid dead, unknown start alive" {
  needs_proc_info
  sleep 30 &
  a=$!
  run id_alive "$(proc_id "$a")"
  assert_success
  run id_alive "$a@Mon Jan 1 00:00:00 2001"
  assert_failure
  run id_alive "$a@" # start time wasn't recorded: fail closed
  assert_success
  run id_alive "$a"
  assert_success
  kill "$a"
  wait "$a" 2>/dev/null || true
  run id_alive "$(proc_id "$a")"
  assert_failure
  run id_alive 'not-a-pid@x'
  assert_failure
}

# ---- needs_proc_info (test/helpers.bash) ------------------------------------------------

@test "needs_proc_info: skips where ps is blocked, but never in CI" {
  stub="$BATS_TEST_TMPDIR/stub"
  mkdir -p "$stub"
  printf '#!/bin/sh\nexit 1\n' >"$stub/ps"
  chmod +x "$stub/ps"
  # The helper itself, with skip replaced by a marker, so this holds on every platform
  # (on Linux the proc functions read /proc and don't need ps at all).
  probe() {
    # shellcheck disable=SC2016 # expanded by the inner bash, from its arguments
    env "$@" PATH="$stub:$PATH" bash -c '
      skip() { echo "SKIPPED: $*"; exit 0; }
      . "$1/test/helpers.bash" 2>/dev/null
      needs_proc_info
      echo RAN' _ "$REPO_ROOT"
  }
  run probe -u CI
  assert_output --partial 'SKIPPED: ps/sysctl blocked'
  run probe CI=1
  assert_output 'RAN'
}
