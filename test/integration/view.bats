#!/usr/bin/env bats
# The review pane: a header when a round starts and a verdict banner when it ends; colors
# only on a terminal; nothing from a file or a reviewer reaches the terminal raw.

load '../helpers'
load '../lib/cr'

setup() {
  cr_setup
  # Display settings never leak in from the caller; each test sets what it is about.
  unset NO_COLOR REX_PAIR_COLOR COLUMNS LC_CTYPE LANG
  export TERM=xterm-256color LC_ALL=C
}

esc() { [[ "$output" == *$'\033'* ]]; }
banner_line() { printf '%s\n' "$output" | grep -E "^=== $1" | head -n 1; }

@test "view: the header comes once, before the banner; an audit shows audit and base" {
  MOCK_VERDICT=SHIP cr_start rev-view-0001
  assert_success
  assert_equal "$(printf '%s\n' "$output" | grep -c '^=== rex-pair - round 1 - codex ')" 1
  assert_line "    plan    $(basename "$PLAN")"
  assert_line --regexp '^    run     rev-view-0001    started [0-9:]{8}$'
  h="$(printf '%s\n' "$output" | grep -n '^=== rex-pair' | cut -d: -f1)"
  b="$(printf '%s\n' "$output" | grep -n '^=== SHIP' | cut -d: -f1)"
  [ "$h" -lt "$b" ] || fail "header after banner"
  MOCK_VERDICT=SHIP cr_diff rev-view-0001
  assert_success
  assert_line --partial '=== rex-pair - audit 1 - codex '
  assert_line --regexp '^    base    [0-9a-f]{12}$'
}

@test "view: SHIP banner with a duration, then the review path" {
  MOCK_VERDICT=SHIP cr_start rev-view-0002
  assert_line --regexp '^=== SHIP - round 1 - codex - [0-9]+s ='
  assert_line "    review  $(run_dir rev-view-0002)/round-1.review.md"
}

@test "view: HOLD counts findings, and shows no count when there are none" {
  body="$BATS_TEST_TMPDIR/body.md"
  printf '%s\n' '- **Finding 1 — Resolved:** old' '1. **High — a**' '2. **Medium — b**' \
    '3. **Low — c**' '' 'VERDICT: HOLD' >"$body"
  MOCK_BODY_FILE="$body" cr_start rev-view-0003
  assert_line --regexp '^=== HOLD - round 1 - codex - 3 findings - [0-9]+s ='
  printf '%s\n' 'Nothing structured.' '' 'VERDICT: HOLD' >"$body"
  MOCK_BODY_FILE="$body" cr_round rev-view-0003
  assert_line --regexp '^=== HOLD - round 2 - codex - [0-9]+s ='
  refute_output --partial '0 findings'
}

@test "view: failed, failed with a verdict, timeout and invalid get their own banners" {
  MOCK_EXIT=1 MOCK_STDERR=boom cr_start rev-view-0004
  assert_line --regexp '^=== FAILED \(said SHIP\) - round 1 - '
  assert_line '    error   boom'
  refute_line --regexp '^=== SHIP'
  REX_PAIR_TIMEOUT=2 MOCK_SLEEP=60 cr_round rev-view-0004
  assert_line --regexp '^=== TIMEOUT - round 2 - '
  MOCK_VERDICT=none cr_round rev-view-0004
  assert_line --regexp '^=== INVALID - round 3 - '
  # A review that finished without a verdict is not "stopped", and has no error line.
  refute_output --partial 'stopped before'
  refute_line --regexp '^    error'
}

@test "view: color only when asked for on a non-terminal; NO_COLOR and TERM=dumb win" {
  MOCK_VERDICT=SHIP cr_start rev-view-0005
  if esc; then fail "color without a terminal"; fi
  REX_PAIR_COLOR=always MOCK_VERDICT=SHIP cr_round rev-view-0005
  if ! esc; then fail "no color with REX_PAIR_COLOR=always"; fi
  assert_output --partial $'\033[0m'
  NO_COLOR=1 REX_PAIR_COLOR=always MOCK_VERDICT=SHIP cr_round rev-view-0005
  if esc; then fail "color despite NO_COLOR"; fi
  TERM=dumb REX_PAIR_COLOR=always MOCK_VERDICT=SHIP cr_round rev-view-0005
  if esc; then fail "color despite TERM=dumb"; fi
  REX_PAIR_COLOR=bogus MOCK_VERDICT=SHIP cr_round rev-view-0005
  if esc; then fail "REX_PAIR_COLOR=bogus is not auto"; fi
}

@test "view: ASCII without UTF-8, box characters with it; the rule fits the width" {
  COLUMNS=60 MOCK_VERDICT=SHIP cr_start rev-view-0006
  l="$(banner_line SHIP)"
  assert_equal "${#l}" 59
  COLUMNS=x MOCK_VERDICT=SHIP cr_round rev-view-0006
  l="$(banner_line SHIP)"
  assert_equal "${#l}" 79
  COLUMNS=500 MOCK_VERDICT=SHIP cr_round rev-view-0006
  l="$(banner_line SHIP)"
  assert_equal "${#l}" 199
  unset LC_ALL
  LANG=en_US.UTF-8 MOCK_VERDICT=SHIP cr_round rev-view-0006
  assert_output --partial '━━━ SHIP · round 4 · '
}

@test "view: control characters in a plan name or a reviewer error never reach the pane" {
  odd="$PLANS/odd$(printf '\033')[31mname.md"
  printf '# Odd\n' >"$odd"
  MOCK_EXIT=1 MOCK_STDERR="$(printf 'bad\033[2Jthing\r')" cr_start rev-view-0007 "$odd"
  if esc; then fail "ESC reached the pane"; fi
  [[ "$output" != *$'\r'* ]] || fail "CR reached the pane"
  assert_line '    plan    odd[31mname.md'
  assert_line '    error   bad[2Jthing'
}

@test "view: a reviewer message with escapes, and the whole pane output stays clean" {
  odd="$PLANS/odd2$(printf '\033')[2Jname.md"
  printf '# Odd\n' >"$odd"
  MOCK_MESSAGE="$(printf 'BEFORE\033[2J\033[31m\rMID\nAFTER')" MOCK_VERDICT=SHIP cr_start rev-view-0008 "$odd"
  assert_success
  if esc; then fail "ESC reached the pane"; fi
  [[ "$output" != *$'\r'* ]] || fail "CR reached the pane"
  assert_line --partial 'rex-pair: review rev-view-0008 of '
}

@test "view: an early exit after the round exists prints one FAILED banner and releases the lock" {
  MOCK_VERDICT=SHIP cr_start rev-view-0009
  mkdir "$(run_dir rev-view-0009)/round-2.scratch" # the record can't be written there
  cr_round rev-view-0009
  assert_failure
  assert_output --partial 'cannot record the scratch folder'
  assert_equal "$(printf '%s\n' "$output" | grep -c '^=== FAILED')" 1
  assert_line '    error   stopped before the review finished'
  assert [ ! -e "$(plan_dir)/lock" ]
  # The next round (3) is not refused for a stale lock.
  MOCK_VERDICT=SHIP cr_round rev-view-0009
  assert_success
}
