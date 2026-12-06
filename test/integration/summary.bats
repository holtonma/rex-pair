#!/usr/bin/env bats
# rex-pair summary: one review's rounds and audits as Markdown for a PR, or as JSON.
# Read-only. Review text is untrusted: headlines come out only as inline code spans.
# shellcheck disable=SC2016,SC2030,SC2031,SC2153 # PLANS comes from cr_setup; backticks in single quotes are Markdown, not shell

load '../helpers'
load '../lib/cr'

setup() { cr_setup; }

LIMIT="You've hit your usage limit. Upgrade to Pro or try again at 3:12 PM."

cr_summary() { run "$CR" summary "$@" -- "$PLAN"; }
body() { # FILE LINE... : a review body with these lines, then a verdict
  local f="$1"
  shift
  printf '%s\n' "Intro." "$@" "" "VERDICT: HOLD" >"$f"
}
sjson() { "$CR" summary --json -- "$PLAN"; }

@test "summary: rounds and audits, the header, and each finding's headline" {
  b1="$BATS_TEST_TMPDIR/b1" b2="$BATS_TEST_TMPDIR/b2"
  body "$b1" '1. **Medium — the first thing.**' 'details' '### 2. Low: the `second` thing'
  body "$b2" '**1. High: one more**' '- Earlier 1: resolved, because.'
  MOCK_BODY_FILE="$b1" cr_start rev-sum-0001
  MOCK_BODY_FILE="$b2" cr_round rev-sum-0001
  MOCK_VERDICT=SHIP cr_round rev-sum-0001
  MOCK_VERDICT=SHIP cr_diff rev-sum-0001
  base="$(git -C "$TREPO" rev-parse HEAD | cut -c 1-12)"
  cr_summary
  assert_success
  assert_line --index 0 '#### Review history (rex-pair)'
  assert_line "Review \`rev-sum-0001\` of \`my-plan.md\`, base \`$base\`. Reviewer: codex."
  assert_line '| Step | Reviewer | Result | Findings |'
  assert_line '| Round 1 | codex | HOLD | 2 |'
  assert_line '| Round 2 | codex | HOLD | 1 |'
  assert_line '| Round 3 | codex | SHIP | 1 |'
  assert_line '| Audit 1 | codex | SHIP | 1 |'
  assert_line '**Round 1** (HOLD)'
  assert_line '1. `Medium — the first thing.`'
  assert_line '2. ``Low: the `second` thing``'
  assert_line '1. `High: one more`'
  refute_output --partial 'Earlier 1'
  # The rows come in order: rounds, then audits.
  [[ "$output" == *"Round 1 |"*"Round 2 |"*"Round 3 |"*"Audit 1 |"* ]] || fail "rows out of order"
}

@test "summary: headlines are quoted as code spans, cleaned and cut" {
  b="$BATS_TEST_TMPDIR/b"
  tail="$(printf 'x%.0s' $(seq 1 300))"
  # Bytes, not $'\u...' (bash 3.2 has no \u): U+202E (a bidi override), U+200B (zero width).
  rlo="$(printf '\342\200\256')" zws="$(printf '\342\200\213')"
  body "$b" "1. **High — @someone #12 <img src=x> https://e.com/a \`\`run\`\` "$'\033[2J'"$rlo""rev""$zws""z $tail**"
  MOCK_BODY_FILE="$b" cr_start rev-sum-0002
  cr_summary
  assert_success
  line="$(printf '%s\n' "$output" | grep '^1\. ')"
  [[ "$line" != *$'\033'* ]] || fail "ESC in the output"
  [[ "$line" != *"$rlo"* ]] || fail "a bidi override in the output"
  [[ "$line" != *"$zws"* ]] || fail "a zero-width space in the output"
  # One code span, fenced by three backticks (the text has a run of two).
  [[ "$line" == '1. ```High — @someone #12 <img src=x> https://e.com/a ``run`` [2Jrevz xxx'*'…```' ]] ||
    fail "not one code span: $line"
  text="${line#1. \`\`\`}"
  text="${text%\`\`\`}"
  [ "$(printf '%s' "$text" | jq -R 'length')" -eq 161 ] || fail "not cut to 160 + …"
  # The table holds none of the review's text.
  refute_line --regexp '^\|.*(someone|img)'
}

@test "summary: at most 20 headlines per item, then how many more" {
  b="$BATS_TEST_TMPDIR/b"
  lines=()
  for i in $(seq 1 25); do lines+=("$i. **Low — finding $i**"); done
  body "$b" "${lines[@]}"
  MOCK_BODY_FILE="$b" cr_start rev-sum-0003
  cr_summary
  assert_line '| Round 1 | codex | HOLD | 25 |'
  assert_line '20. `Low — finding 20`'
  refute_line --partial 'finding 21'
  assert_line '…and 5 more'
}

@test "summary: a usage-limit fallback shows FAILED, the switch and the rerun" {
  MOCK_VERDICT=HOLD cr_start rev-sum-0004
  REX_PAIR_FALLBACK=claude MOCK_FAIL_EVENT="$LIMIT" MOCK_VERDICT=SHIP cr_round rev-sum-0004
  assert_success
  cr_summary
  assert_success
  assert_output --partial 'Reviewer: codex, then claude from round 3 (usage limit).'
  assert_line '| Round 2 | codex | FAILED (usage limit; rerun as round 3) | – |'
  assert_line --regexp '^\| Round 3 \| claude \| SHIP \| [0-9]+ \|$'
}

@test "summary: an audit switch says 'from audit N'; a bad 'before' is left out" {
  MOCK_VERDICT=SHIP cr_start rev-sum-0005
  run "$CR" review --diff --run rev-sum-0005 --reviewer claude -- "$PLAN"
  assert_success
  cr_summary
  assert_output --partial 'Reviewer: codex, then claude from audit 1 (asked).'
  assert_line --regexp '^\| Audit 1 \| claude \| SHIP \| [0-9]+ \|$'
  rj="$(run_dir rev-sum-0005)/run.json"
  jq '.switches[0].before = "x;y" | .switches[0].reason = "<b>"' "$rj" >"$rj.new" && mv "$rj.new" "$rj"
  cr_summary
  assert_output --partial 'Reviewer: codex, then claude.'
}

@test "summary: hostile status fields become ?, unknown and no verdict" {
  MOCK_VERDICT=HOLD cr_start rev-sum-0006
  MOCK_VERDICT=SHIP cr_round rev-sum-0006
  s1="$(run_dir rev-sum-0006)/round-1.status.json" s2="$(run_dir rev-sum-0006)/round-2.status.json"
  jq '.reviewer = "x;rm" | .outcome = "weird"' "$s1" >"$s1.new" && mv "$s1.new" "$s1"
  jq '.verdict = "MAYBE"' "$s2" >"$s2.new" && mv "$s2.new" "$s2"
  cr_summary
  assert_success
  assert_line '| Round 1 | ? | unknown | 1 |'
  assert_line '| Round 2 | codex | FAILED | 1 |'
  printf '{' >"$s1"
  cr_summary
  assert_line '| Round 1 | ? | unreadable | 1 |'
}

@test "summary: --run picks a review; the default is the current one" {
  MOCK_VERDICT=HOLD cr_start rev-sum-0007
  MOCK_VERDICT=SHIP cr_start rev-sum-0008
  cr_summary
  assert_output --partial 'Review `rev-sum-0008`'
  cr_summary --run rev-sum-0007
  assert_success
  assert_output --partial 'Review `rev-sum-0007`'
  assert_line '| Round 1 | codex | HOLD | 1 |'
}

@test "summary: no review, an unknown --run, a bad ID, or a damaged current file" {
  cr_summary
  assert_failure
  assert_output 'rex-pair: no review of this plan yet.'
  MOCK_VERDICT=SHIP cr_start rev-sum-0009
  cr_summary --run rev-sum-nope
  assert_failure
  assert_output 'rex-pair: no review rev-sum-nope for this plan.'
  cr_summary --run ../x
  assert_failure
  assert_output --partial 'review ID must be'
  printf '../x\n' >"$(plan_dir)/current"
  cr_summary
  assert_failure
  assert_output 'rex-pair: no review of this plan yet.'
}

@test "summary: --json has the record the Markdown is built from" {
  b="$BATS_TEST_TMPDIR/b"
  body "$b" '1. **Medium — one**' '2. **Low — two**'
  MOCK_BODY_FILE="$b" cr_start rev-sum-0010
  out="$(sjson)"
  assert_equal "$(jq -r '.run' <<<"$out")" rev-sum-0010
  assert_equal "$(jq -r '.plan' <<<"$out")" my-plan.md
  assert_equal "$(jq -r '.base | length' <<<"$out")" 12
  assert_equal "$(jq -c '.reviewers' <<<"$out")" '[{"name":"codex","from":null,"reason":null}]'
  assert_equal "$(jq -c '.items[0] | [.kind, .n, .reviewer, .result, .findings_total, .findings]' <<<"$out")" \
    '["round",1,"codex","HOLD",2,["Medium — one","Low — two"]]'
}

@test "summary: read-only, nothing under the plans folder changes" {
  MOCK_VERDICT=HOLD cr_start rev-sum-0011
  MOCK_VERDICT=SHIP cr_diff rev-sum-0011
  snap() {
    find "$PLANS" \( -type f -o -type l \) | LC_ALL=C sort | while IFS= read -r f; do
      printf '%s %s %s\n' "$f" "$(cksum <"$f")" "$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f")"
    done
  }
  before="$(snap)"
  cr_summary
  assert_success
  cr_summary --json
  assert_success
  assert_equal "$(snap)" "$before"
}

@test "summary: a hostile plan name is cleaned before it is quoted" {
  PLAN="$PLANS/$(printf 'evil\033[2J\342\200\256x')-plan.md"
  printf '# Plan\n' >"$PLAN"
  MOCK_VERDICT=SHIP cr_start rev-sum-0012
  cr_summary
  assert_success
  [[ "$output" != *$'\033'* ]] || fail "ESC reached the output"
  [[ "$output" != *"$(printf '\342\200\256')"* ]] || fail "a bidi override reached the output"
  assert_output --partial 'Review `rev-sum-0012` of `evil[2Jx-plan.md`'
  assert_equal "$(sjson | jq -r .plan)" 'evil[2Jx-plan.md'
}

@test "summary: each step's model and effort, checked, next to the reviewer" {
  REX_PAIR_CODEX_MODEL=gpt-x.1 REX_PAIR_CODEX_EFFORT=high MOCK_VERDICT=HOLD cr_start rev-sum-0013
  MOCK_VERDICT=SHIP cr_round rev-sum-0013
  cr_summary
  assert_success
  assert_line '| Round 1 | codex (`gpt-x.1`, high) | HOLD | 1 |'
  assert_line '| Round 2 | codex | SHIP | 1 |'
  assert_equal "$(sjson | jq -c '[.items[] | [.model, .effort]]')" '[["gpt-x.1","high"],[null,null]]'
  # Hand-edited values that fail the checks are left out.
  s="$(run_dir rev-sum-0013)/round-1.status.json"
  jq '.model = "`x` @y" | .effort = "<b>"' "$s" >"$s.new" && mv "$s.new" "$s"
  cr_summary
  assert_line '| Round 1 | codex | HOLD | 1 |'
}
