#!/usr/bin/env bats
# The review pane's display helpers (lib/rex-pair/view.sh) and die's sanitizing.

# shellcheck disable=SC2030,SC2031 # each test sets its own locale
load '../helpers'
bats_require_minimum_version 1.5.0

setup() {
  # shellcheck source=../../lib/rex-pair/common.sh
  . "$REPO_ROOT/lib/rex-pair/common.sh"
  # shellcheck source=../../lib/rex-pair/view.sh
  . "$REPO_ROOT/lib/rex-pair/view.sh"
}

@test "count_findings: top-level severity lines with a separator, and nothing else" {
  f="$BATS_TEST_TMPDIR/review.md"
  cat >"$f" <<'MD'
Intro text mentioning High risk in passing.
1. **Medium — Something.**
### 1. Medium: from the Claude reviewer
### 3. Low/Medium: mixed severity
- **High**: bulleted bold
2. low: lower case
- High-level: not a finding
  - Low risk because it is nested
Highlight: not a finding
- **Finding 1 — Resolved:** an earlier finding
   1. **High — indented, so not counted**

VERDICT: HOLD
MD
  run count_findings "$f"
  assert_output 5
  run count_findings "$BATS_TEST_TMPDIR/missing.md"
  assert_output 0
  printf 'nothing here\n' >"$f"
  run count_findings "$f"
  assert_output 0
}

@test "fmt_secs: seconds, minutes, hours" {
  run fmt_secs 0
  assert_output 0s
  run fmt_secs 59
  assert_output 59s
  run fmt_secs 61
  assert_output 1m01s
  run fmt_secs 3600
  assert_output 1h00m
  run fmt_secs 3725
  assert_output 1h02m
  run fmt_secs x
  assert_output 0s
}

@test "view_program: every adapter's live view drops ESC and CR, and keeps line breaks" {
  msg="BEFORE"$'\033'"[2J"$'\033'"[31m"$'\r'"MID"$'\n'"AFTER"
  for name in codex claude gemini; do
    case "$name" in
      codex) ev="$(jq -cn --arg t "$msg" '{type: "item.completed", item: {type: "agent_message", text: $t}}')" ;;
      claude) ev="$(jq -cn --arg t "$msg" '{type: "assistant", message: {content: [{type: "text", text: $t}]}}')" ;;
      gemini) ev="$(jq -cn --arg t "$msg" '{type: "message", role: "assistant", content: $t}')" ;;
    esac
    # shellcheck disable=SC2016 # expanded by the inner bash, from its arguments
    prog="$(bash -c 'die() { exit 2; }; . "$1"; reviewer_view_filter' _ "$REPO_ROOT/lib/rex-pair/reviewers/$name.sh")"
    run jq -R -r "fromjson? | select(type == \"object\") | $(view_program "$prog")" <<<"$ev"
    assert_success
    [[ "$output" != *$'\033'* ]] || fail "$name: ESC reached the pane"
    [[ "$output" != *$'\r'* ]] || fail "$name: CR reached the pane"
    assert_equal "${lines[0]}" "BEFORE[2J[31mMID"
    assert_equal "${lines[1]}" "AFTER"
  done
}

@test "die: no control characters reach the pane, but a newline does" {
  run bash -c '. "$1/lib/rex-pair/common.sh"; die "$(printf "bad\033[2J\rpath\nnext")"' _ "$REPO_ROOT"
  assert_equal "$status" 2
  [[ "$output" != *$'\033'* ]] || fail "ESC in die output"
  [[ "$output" != *$'\r'* ]] || fail "CR in die output"
  assert_line --index 0 'rex-pair: bad[2Jpath'
  assert_line --index 1 'next'
}

@test "print_banner: the first non-empty line of an error, and no error line without one" {
  unset REX_PAIR_COLOR LC_CTYPE LANG COLUMNS
  export LC_ALL=C
  style_init
  run print_banner failed "" round 1 5 "$(printf '\nAPI Error: 529\nOverloaded, retry')" "$BATS_TEST_TMPDIR/none.md"
  assert_line '    error   API Error: 529'
  refute_output --partial 'Overloaded'
  run print_banner invalid "" round 2 5 "" "$BATS_TEST_TMPDIR/none.md"
  assert_line --partial 'INVALID - round 2 - 5s'
  refute_line --regexp '^    error'
}

@test "outcome_label: every outcome, and a verdict on one that didn't finish ok" {
  run outcome_label ok SHIP
  assert_output SHIP
  run outcome_label ok HOLD
  assert_output HOLD
  run outcome_label ok ""
  assert_output FAILED
  run outcome_label failed SHIP
  assert_output 'FAILED (said SHIP)'
  run outcome_label timeout ""
  assert_output TIMEOUT
  run outcome_label invalid ""
  assert_output INVALID
  run outcome_label abandoned HOLD
  assert_output 'ABANDONED (said HOLD)'
}

@test "notify_mode: off by default, on, desktop, bell, and a warning for anything else" {
  # shellcheck source=../../lib/rex-pair/notify.sh
  . "$REPO_ROOT/lib/rex-pair/notify.sh"
  for v in "" 0 off OFF no false False; do
    REX_PAIR_NOTIFY="$v" run notify_mode
    assert_output none
  done
  for v in 1 on On yes TRUE; do
    REX_PAIR_NOTIFY="$v" run notify_mode
    assert_output both
  done
  REX_PAIR_NOTIFY=Desktop run notify_mode
  assert_output desktop
  REX_PAIR_NOTIFY=bell run notify_mode
  assert_output bell
  REX_PAIR_NOTIFY=loud run --separate-stderr notify_mode
  assert_output none
  assert_equal "$stderr" 'rex-pair: REX_PAIR_NOTIFY must be on, off, desktop or bell; no notification sent.'
}

@test "reviewer_app: the reviewer's program ID for Rex's chip, or nothing" {
  [ "$(reviewer_app codex)" = codex ]
  [ "$(reviewer_app gemini)" = gemini ]
  [ "$(reviewer_app claude)" = claude-code ]
  [ "$(reviewer_app a-b.c_d+e)" = a-b.c_d+e ]
  [ "$(reviewer_app "$(printf '%032d' 0)")" = "$(printf '%032d' 0)" ]
  for bad in '' 'bad name' "$(printf '%033d' 0)" 'é' 'a:b' 'a;b' $'a\nb'; do
    [ -z "$(reviewer_app "$bad")" ] || fail "accepted: $bad"
  done
}

@test "print_banner: the reviewer after the round, when given" {
  unset REX_PAIR_COLOR LC_CTYPE LANG COLUMNS
  export LC_ALL=C
  style_init
  run print_banner ok SHIP round 2 63 "" "$BATS_TEST_TMPDIR/none.md" claude
  assert_line --partial 'SHIP - round 2 - claude - 1m03s'
  run print_banner failed "" diff 1 5 "usage limit" "$BATS_TEST_TMPDIR/none.md" codex
  assert_line --partial 'FAILED - audit 1 - codex - 5s'
  assert_line '    error   usage limit'
}

@test "count_findings: the bold-number, comma and parenthesis forms count; earlier-finding lines don't" {
  f="$BATS_TEST_TMPDIR/review.md"
  cat >"$f" <<'MD'
**1. Low: bold around the number**
1. **Low, `file:3`:** a comma after the severity
**High (very likely a compile error) — a parenthesis**
### 2. Medium: a heading
**Low 1: a digit after the severity**
- **Medium 1 — resolved**
**High 1 (round 1): open**
High “quoted” words
- Earlier 1: High, resolved.
MD
  run count_findings "$f"
  assert_output 4
  run finding_headlines "$f"
  assert_equal "${#lines[@]}" 4
  assert_line --index 0 '**1. Low: bold around the number**'
  # shellcheck disable=SC2016 # Markdown backticks
  assert_line --index 1 '1. **Low, `file:3`:** a comma after the severity'
  assert_line --index 2 '**High (very likely a compile error) — a parenthesis**'
  assert_line --index 3 '### 2. Medium: a heading'
  run finding_headlines "$BATS_TEST_TMPDIR/missing.md"
  assert_output ''
}

@test "count_findings and finding_headlines: a NUL byte doesn't make the file binary" {
  f="$BATS_TEST_TMPDIR/review.md"
  printf '1. **High — one**\n\000\n2. **Low — two**\n' >"$f"
  run count_findings "$f"
  assert_output 2
  run finding_headlines "$f"
  refute_output --partial 'Binary file'
  assert_line --index 0 '1. **High — one**'
  assert_line --index 1 '2. **Low — two**'
}
