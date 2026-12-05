#!/usr/bin/env bats
# The opt-in notification when a round finishes (REX_PAIR_NOTIFY). cr_setup points
# REX_PAIR_NOTIFY_BIN at the notifier mock, so no test reaches a real osascript or notify-send.

load '../helpers'
load '../lib/cr'

setup() {
  cr_setup
  unset NO_COLOR REX_PAIR_COLOR COLUMNS LC_CTYPE LANG
  export TERM=xterm-256color LC_ALL=C
}

# Every notifier call's arguments (without the pid line), one per line, calls separated by "--".
notify_calls() {
  [ -f "$MOCK_LOG" ] || return 0
  awk '/^--- /{ on = ($0 == "--- notify"); if (on && n++) print "--"; next } on && !/^pid [0-9]+$/' "$MOCK_LOG"
}
notify_count() { grep -c '^--- notify$' "$MOCK_LOG" 2>/dev/null || true; }
bells() { printf '%s' "$output" | tr -cd '\a' | wc -c | tr -d ' '; }

@test "notify: off by default, no notifier and no bell" {
  MOCK_VERDICT=SHIP cr_start rev-notify-01
  assert_success
  assert_equal "$(notify_count)" 0
  assert_equal "$(bells)" 0
}

@test "notify: on, macOS: a fixed AppleScript with the text as argv, and one bell" {
  body="$BATS_TEST_TMPDIR/body.md"
  printf '%s\n' '1. **High — a**' '2. **Medium — b**' '3. **Low — c**' '' 'VERDICT: HOLD' >"$body"
  REX_PAIR_NOTIFY=1 REX_PAIR_TEST_OS=Darwin MOCK_BODY_FILE="$body" cr_start rev-notify-02
  assert_success
  assert_equal "$(bells)" 1
  run notify_calls
  assert_output "$(printf '%s\n' -e 'on run argv' -e \
    'display notification (item 2 of argv) with title (item 1 of argv) subtitle (item 3 of argv)' \
    -e 'end run' rex-pair 'round 1 HOLD (3 findings)' my-plan.md)"
}

@test "notify: elsewhere, notify-send with --, and a non-ASCII plan name intact" {
  REX_PAIR_NOTIFY=on REX_PAIR_TEST_OS=Linux MOCK_VERDICT=SHIP cr_start rev-notify-03
  assert_success
  run notify_calls
  assert_output "$(printf '%s\n' -- rex-pair 'round 1 SHIP - my-plan.md')"
  : >"$MOCK_LOG"
  uplan="$PLANS/plän-ü.md"
  printf '# Plan\n' >"$uplan"
  REX_PAIR_NOTIFY=on REX_PAIR_TEST_OS=Linux MOCK_VERDICT=SHIP cr_start rev-notify-33 "$uplan"
  assert_success
  run notify_calls
  assert_line 'round 1 SHIP - plän-ü.md'
}

@test "notify: desktop, bell, mixed case, and a value it doesn't know" {
  REX_PAIR_NOTIFY=desktop MOCK_VERDICT=SHIP cr_start rev-notify-04
  assert_equal "$(notify_count)" 1
  assert_equal "$(bells)" 0
  REX_PAIR_NOTIFY=BELL MOCK_VERDICT=SHIP cr_round rev-notify-04
  assert_equal "$(notify_count)" 1
  assert_equal "$(bells)" 1
  REX_PAIR_NOTIFY=On MOCK_VERDICT=SHIP cr_round rev-notify-04
  assert_equal "$(notify_count)" 2
  assert_equal "$(bells)" 1
  REX_PAIR_NOTIFY=bogus MOCK_VERDICT=SHIP cr_round rev-notify-04
  assert_success
  assert_equal "$(notify_count)" 2
  assert_equal "$(bells)" 0
  assert_line 'rex-pair: REX_PAIR_NOTIFY must be on, off, desktop or bell; no notification sent.'
}

@test "notify: an audit, and a failed round that printed a verdict still exits non-zero" {
  MOCK_VERDICT=SHIP cr_start rev-notify-05
  REX_PAIR_NOTIFY=desktop REX_PAIR_TEST_OS=Darwin MOCK_VERDICT=SHIP cr_diff rev-notify-05
  assert_success
  run notify_calls
  assert_line 'audit 1 SHIP'
  : >"$MOCK_LOG"
  REX_PAIR_NOTIFY=desktop REX_PAIR_TEST_OS=Darwin MOCK_EXIT=1 cr_round rev-notify-05
  assert_failure
  run notify_calls
  assert_line 'round 2 FAILED (said SHIP)'
}

@test "notify: an early exit notifies once, releases the lock, and still shows a warning" {
  MOCK_VERDICT=SHIP cr_start rev-notify-06
  : >"$MOCK_LOG"
  mkdir "$(run_dir rev-notify-06)/round-2.scratch" # the record can't be written there
  REX_PAIR_NOTIFY=desktop REX_PAIR_TEST_OS=Darwin cr_round rev-notify-06
  assert_failure
  assert_equal "$(notify_count)" 1
  run notify_calls
  assert_line 'round 2 FAILED'
  assert [ ! -e "$(plan_dir)/lock" ]
  mkdir "$(run_dir rev-notify-06)/round-3.scratch"
  REX_PAIR_NOTIFY=bogus cr_round rev-notify-06
  assert_failure
  assert_line 'rex-pair: REX_PAIR_NOTIFY must be on, off, desktop or bell; no notification sent.'
}

@test "notify: a hostile plan name is one clean argument, after the fixed title" {
  odd="$PLANS/-x$(printf '\033')[2J.md"
  printf '# Odd\n' >"$odd"
  REX_PAIR_NOTIFY=desktop REX_PAIR_TEST_OS=Darwin MOCK_VERDICT=SHIP cr_start rev-notify-07 "$odd"
  assert_success
  run notify_calls
  [[ "$output" != *$'\033'* ]] || fail "ESC reached the notifier"
  assert_equal "${lines[6]}" rex-pair
  assert_equal "${lines[8]}" '-x[2J.md'
  assert_equal "${#lines[@]}" 9
}

@test "notify: a hung notifier is ended, with its process group, and the round finishes" {
  start=$SECONDS
  REX_PAIR_NOTIFY=desktop REX_PAIR_TEST_NOTIFY_WAIT=5 MOCK_NOTIFY_SLEEP=30 MOCK_VERDICT=SHIP \
    cr_start rev-notify-08
  assert_success
  [ $((SECONDS - start)) -lt 15 ] || fail "the round waited for the notifier"
  refute_output --partial Terminated
  assert_equal "$(jq -r .outcome "$(run_dir rev-notify-08)/round-1.status.json")" ok
  pid="$(sed -n 's/^pid //p' "$MOCK_LOG" | head -n 1)"
  [ -n "$pid" ] || fail "the notifier never ran"
  if kill -0 "$pid" 2>/dev/null; then fail "the notifier ($pid) is still running"; fi

  # A wrapper whose child hangs: the whole group is ended, the child too.
  : >"$MOCK_LOG"
  start=$SECONDS
  REX_PAIR_NOTIFY=desktop REX_PAIR_TEST_NOTIFY_WAIT=5 MOCK_NOTIFY_SLEEP=30 MOCK_NOTIFY_CHILD=1 \
    MOCK_VERDICT=SHIP cr_round rev-notify-08
  assert_success
  [ $((SECONDS - start)) -lt 15 ] || fail "the round waited for the notifier"
  child="$(sed -n 's/^child //p' "$MOCK_LOG" | head -n 1)"
  [ -n "$child" ] || fail "the wrapper never started its child"
  if kill -0 "$child" 2>/dev/null; then fail "the wrapper's child ($child) is still running"; fi
}

@test "notify: a notifier that ignores TERM is killed, and the round finishes" {
  start=$SECONDS
  REX_PAIR_NOTIFY=desktop REX_PAIR_TEST_NOTIFY_WAIT=5 MOCK_NOTIFY_SLEEP=30 MOCK_NOTIFY_NOTERM=1 \
    MOCK_VERDICT=SHIP cr_start rev-notify-10
  assert_success
  [ $((SECONDS - start)) -lt 15 ] || fail "the round waited for the notifier"
  pid="$(sed -n 's/^pid //p' "$MOCK_LOG" | head -n 1)"
  [ -n "$pid" ] || fail "the notifier never ran"
  if kill -0 "$pid" 2>/dev/null; then fail "the notifier ($pid) is still running"; fi
  refute_output --partial Killed
}

@test "notify: no notifier found is one line, and the round still finishes" {
  REX_PAIR_NOTIFY=desktop REX_PAIR_NOTIFY_BIN="$BATS_TEST_TMPDIR/missing" MOCK_VERDICT=SHIP \
    cr_start rev-notify-09
  assert_success
  assert_line 'rex-pair: no desktop notifier (osascript or notify-send) found; set REX_PAIR_NOTIFY=bell for a terminal bell.'
}
