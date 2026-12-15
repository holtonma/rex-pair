#!/usr/bin/env bats
# limit_reset_epoch (lib/rex-pair/round.sh): when a usage-limit message says the limit
# resets. Fixed NOW and TZ, so every answer is exact.

load '../helpers'

setup() {
  # shellcheck source=../../lib/rex-pair/common.sh
  . "$REPO_ROOT/lib/rex-pair/common.sh"
  # shellcheck source=../../lib/rex-pair/view.sh
  . "$REPO_ROOT/lib/rex-pair/view.sh"
  # shellcheck source=../../lib/rex-pair/round.sh
  . "$REPO_ROOT/lib/rex-pair/round.sh"
  export TZ=UTC
  NOW=1765454400 # 2025-12-11T12:00:00Z, a Thursday
}

reset_of() { TZ="${2:-UTC}" limit_reset_epoch "$1" "$NOW"; }

@test "limit_reset_epoch: an epoch after a bar" {
  run reset_of 'Claude AI usage limit reached|1765460000'
  assert_output 1765460000
}

@test "limit_reset_epoch: relative times, summed, decimals dropped" {
  run reset_of "You've hit your usage limit. Try again in 2 hours 13 minutes."
  assert_output $((NOW + 2 * 3600 + 13 * 60))
  run reset_of 'quota exceeded, retry in 41.5s'
  assert_output $((NOW + 41))
  run reset_of 'rate limit; resets in 5m'
  assert_output $((NOW + 300))
  run reset_of '429: please retry in 1h 30m'
  assert_output $((NOW + 5400))
  run reset_of 'retry in 1h30m'
  assert_output $((NOW + 5400))
  run reset_of 'usage limit, try again in 2 days'
  assert_output $((NOW + 2 * 86400))
}

@test "limit_reset_epoch: a clock time is the next such local time" {
  run reset_of 'usage limit; try again at 3:05 PM'
  assert_output $((NOW + 3 * 3600 + 300))
  run reset_of 'limit reached, resets 3pm (America/New_York)'
  assert_output $((NOW + 3 * 3600))
  # Already past today: tomorrow.
  run reset_of 'resets at 11:30'
  assert_output $((NOW - 1800 + 86400))
  # Just past (a clock a little off): that moment, not a day later.
  run reset_of 'resets at 11:55'
  assert_output $((NOW - 300))
  run reset_of 'try again at 12:00 AM'
  assert_output $((NOW + 12 * 3600))
  # In another zone, the same words mean that zone's 3 PM (UTC-5: 20:00 UTC).
  run reset_of 'try again at 3:05 PM' America/New_York
  assert_output $((NOW + 8 * 3600 + 300))
}

@test "limit_reset_epoch: a date and time, with or without a year" {
  run reset_of 'try again at Dec 13th, 2025 3:05 PM'
  assert_output $((NOW + 2 * 86400 + 3 * 3600 + 300))
  run reset_of 'try again at December 13 3:05 pm'
  assert_output $((NOW + 2 * 86400 + 3 * 3600 + 300))
}

@test "limit_reset_epoch: a month-day without a year that is past means next year" {
  # Dec 31, 2025 noon: Jan 2 is 2026-01-02.
  NOW=1767182400
  run reset_of 'resets Jan 2 9:00 AM'
  assert_output 1767344400
  # A day back still counts as this year (just past, not next year).
  NOW=1765454400
  run reset_of 'try again at Dec 11 9:00 AM'
  assert_output $((NOW - 3 * 3600))
}

@test "limit_reset_epoch: nothing when no reset time can be read" {
  for t in '429 Too Many Requests' 'usage limit reached' 'resets 5 times' 'try again at 25:00' \
    'try again at 13:00 PM' 'try again at Feb 30x 1:00' ''; do
    run reset_of "$t"
    assert_success
    assert_output ''
  done
}
