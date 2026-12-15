#!/usr/bin/env bats
# Switching a review's reviewer between rounds (review --reviewer), and the automatic rerun
# on the next reviewer after a usage limit. See order.bats for who is chosen, and when.
# The mock codex fails with MOCK_FAIL_EVENT and the mock claude with MOCK_IS_ERROR, each
# read by that mock only, so a fallback round on the other reviewer can still succeed.
# shellcheck disable=SC2030,SC2031

load '../helpers'
load '../lib/cr'

setup() { cr_setup; }

LIMIT="You've hit your usage limit. Upgrade to Pro or try again at 3:12 PM."

cr_switch() { # RUN NAME [review options...]
  run "$CR" review --run "$1" --reviewer "$2" "${@:3}" -- "$PLAN"
}
cr_wait() { run "$CR" wait "$@" -- "$PLAN"; }
runjson() { jq -r "$2" "$(run_dir "$1")/run.json"; }

# ---- review --reviewer ------------------------------------------------------------------

@test "--reviewer switches a run between rounds: fresh session, history kept" {
  MOCK_VERDICT=HOLD cr_start rev-sw-0001
  assert_success
  assert_equal "$(status_of rev-sw-0001 reviewer round-1)" codex
  assert_equal "$(runjson rev-sw-0001 .session)" thread-mock-1

  : >"$MOCK_LOG"
  MOCK_VERDICT=SHIP cr_switch rev-sw-0001 claude
  assert_success
  assert_output --partial 'review rev-sw-0001 switches from codex to claude'
  assert_output --regexp 'round 2 . claude'
  # The new reviewer starts fresh: no resume of codex's session.
  run grep -c '^resume=$' "$MOCK_LOG"
  assert_output 1
  assert_equal "$(status_of rev-sw-0001 reviewer round-1)" codex
  assert_equal "$(status_of rev-sw-0001 reviewer round-2)" claude
  assert_equal "$(runjson rev-sw-0001 .reviewer)" claude
  assert_equal "$(runjson rev-sw-0001 .session)" sess-mock-1
  assert_equal "$(runjson rev-sw-0001 '.switches | length')" 1
  assert_equal "$(runjson rev-sw-0001 '.switches[0] | "\(.from) \(.to) \(.before) \(.reason)"')" \
    'codex claude round-2 asked'
  # The fresh reviewer is told the earlier reviews were someone else's.
  rd="$(run_dir rev-sw-0001)"
  run grep -F 'Earlier reviews in this review, some by another reviewer (read them):' "$rd/round-2.prompt.txt"
  assert_success
  run grep -F "$rd/round-1.review.md" "$rd/round-2.prompt.txt"
  assert_success
  # SHIP from the new reviewer opens the gate for this exact text.
  cr_check
  assert_success
  # Staying on claude resumes its session.
  : >"$MOCK_LOG"
  printf 'more\n' >>"$PLAN"
  MOCK_VERDICT=HOLD cr_switch rev-sw-0001 claude
  assert_equal "$(status_of rev-sw-0001 reviewer round-3)" claude
  run grep -c '^resume=sess-mock-1$' "$MOCK_LOG"
  assert_output 1
  cr_check
  assert_failure
}

@test "--reviewer with the run's own reviewer changes nothing" {
  MOCK_VERDICT=HOLD cr_start rev-sw-0002
  : >"$MOCK_LOG"
  cr_switch rev-sw-0002 codex
  assert_success
  refute_output --partial switches
  assert_equal "$(runjson rev-sw-0002 '.switches // [] | length')" 0
  run grep -c '^resume=thread-mock-1$' "$MOCK_LOG"
  assert_output 1
  # Without a switch, the prompt keeps its old wording.
  run grep -Fx 'Your earlier reviews in this session:' "$(run_dir rev-sw-0002)/round-2.prompt.txt"
  assert_success
  run grep -F 'another reviewer' "$(run_dir rev-sw-0002)/round-2.prompt.txt"
  assert_failure
}

@test "--reviewer with an unknown reviewer fails and leaves the run alone" {
  MOCK_VERDICT=HOLD cr_start rev-sw-0003
  before="$(cat "$(run_dir rev-sw-0003)/run.json")"
  cr_switch rev-sw-0003 nosuch
  assert_failure
  assert_output --partial 'unknown reviewer: nosuch'
  assert_equal "$(cat "$(run_dir rev-sw-0003)/run.json")" "$before"
  assert [ ! -e "$(run_dir rev-sw-0003)/round-2.status.json" ]
}

@test "--diff --reviewer switches an audit, and its prompt lists the plan rounds" {
  MOCK_VERDICT=SHIP cr_start rev-sw-0004
  printf 'change\n' >>"$TREPO/file.txt"
  MOCK_VERDICT=HOLD cr_diff rev-sw-0004
  assert_success
  MOCK_VERDICT=SHIP run "$CR" review --diff --run rev-sw-0004 --reviewer claude -- "$PLAN"
  assert_success
  assert_equal "$(status_of rev-sw-0004 reviewer diff-1)" codex
  assert_equal "$(status_of rev-sw-0004 reviewer diff-2)" claude
  assert_equal "$(runjson rev-sw-0004 '.switches[0].before')" diff-2
  rd="$(run_dir rev-sw-0004)"
  run grep -Fx 'Earlier audits, some by another reviewer (read them):' "$rd/diff-2.prompt.txt"
  assert_success
  run grep -Fx "The plan's review rounds:" "$rd/diff-2.prompt.txt"
  assert_success
  run grep -F "$rd/round-1.review.md" "$rd/diff-2.prompt.txt"
  assert_success
}

@test "--start --reviewer picks the reviewer over REX_PAIR_REVIEWER" {
  REX_PAIR_REVIEWER=codex MOCK_VERDICT=SHIP run "$CR" review --start --run rev-sw-0005 --reviewer claude -- "$PLAN"
  assert_success
  assert_output --partial '(reviewer: claude)'
  assert_equal "$(status_of rev-sw-0005 reviewer round-1)" claude
  assert_equal "$(runjson rev-sw-0005 '.switches // [] | length')" 0
}

@test "--reviewer is for that round: the next one goes by the order again" {
  MOCK_VERDICT=HOLD cr_start rev-sw-0006
  MOCK_VERDICT=HOLD cr_switch rev-sw-0006 claude
  MOCK_VERDICT=HOLD cr_round rev-sw-0006
  assert_success
  assert_output --partial 'review rev-sw-0006 switches from claude to codex'
  assert_equal "$(status_of rev-sw-0006 reviewer round-3)" codex
  assert_equal "$(runjson rev-sw-0006 '[.switches[].reason] | join(", ")')" 'asked, first in the order'
}

# ---- Automatic fallback on a usage limit ---------------------------------------------------

@test "fallback: a usage limit reruns the round on REX_PAIR_FALLBACK in the same review" {
  MOCK_VERDICT=HOLD cr_start rev-fb-0001
  REX_PAIR_FALLBACK=claude MOCK_FAIL_EVENT="$LIMIT" MOCK_VERDICT=SHIP cr_round rev-fb-0001
  assert_success
  assert_output --partial 'fallback usage limit on codex: rerunning as round 3 on claude'
  assert_output --partial 'review rev-fb-0001 switches from codex to claude'
  assert_equal "$(status_of rev-fb-0001 outcome round-2)" failed
  assert_equal "$(status_of rev-fb-0001 'fallback | "\(.reviewer) \(.next)"' round-2)" 'claude 3'
  assert_equal "$(status_of rev-fb-0001 reviewer round-3)" claude
  assert_equal "$(status_of rev-fb-0001 verdict round-3)" SHIP
  assert_equal "$(runjson rev-fb-0001 '.switches[0] | "\(.from) \(.to) \(.before) \(.reason)"')" \
    'codex claude round-3 usage limit'
  # wait for round 2 follows the fallback to round 3.
  cr_wait --run rev-fb-0001 --round 2
  assert_success
  assert_line 'fallback: round 2 failed on codex (usage limit); round 3 runs on claude'
  assert_line 'outcome: ok'
  assert_line 'verdict: SHIP'
  assert_line 'reviewer: claude'
  assert_line "review: $(run_dir rev-fb-0001)/round-3.review.md"
  cr_check
  assert_success
}

@test "fallback: an audit falls back too, keeping its base" {
  MOCK_VERDICT=SHIP cr_start rev-fb-0002
  base="$(git -C "$TREPO" rev-parse HEAD)"
  printf 'change\n' >>"$TREPO/file.txt"
  REX_PAIR_FALLBACK=claude MOCK_FAIL_EVENT="$LIMIT" MOCK_VERDICT=SHIP cr_diff rev-fb-0002 "$PLAN" --base "$base"
  assert_success
  assert_output --partial 'rerunning as audit 2 on claude'
  assert_equal "$(status_of rev-fb-0002 reviewer diff-2)" claude
  assert_equal "$(status_of rev-fb-0002 base_commit diff-2)" "$base"
  cr_wait --run rev-fb-0002 --audit 1
  assert_success
  assert_line 'reviewer: claude'
}

@test "fallback: an error of the reviewer's own falls back too; a HOLD or a review without a verdict never" {
  MOCK_VERDICT=HOLD cr_start rev-fb-0003
  REX_PAIR_FALLBACK=claude MOCK_FAIL_EVENT="model overloaded" cr_round rev-fb-0003
  assert_success
  assert_output --partial 'fallback reviewer error on codex: rerunning as round 3 on claude'
  assert_equal "$(status_of rev-fb-0003 fallback.why round-2)" 'reviewer error'
  rm -f "$HOME/.local/state/rex-pair/limits/codex.json"
  # A HOLD, and a review with no verdict, stay where they are.
  MOCK_VERDICT=HOLD REX_PAIR_FALLBACK=claude run "$CR" review --run rev-fb-0003 --reviewer codex -- "$PLAN"
  assert_success
  MOCK_VERDICT=none REX_PAIR_FALLBACK=claude run "$CR" review --run rev-fb-0003 --reviewer codex -- "$PLAN"
  assert_failure
  assert_equal "$(status_of rev-fb-0003 outcome round-5)" invalid
  assert_equal "$(status_of rev-fb-0003 'fallback // "none"' round-5)" none
  assert [ ! -e "$(run_dir rev-fb-0003)/round-6.status.json" ]
}

@test "fallback: an unknown name in the order is skipped, with the reason" {
  REX_PAIR_FALLBACK=nosuch,claude MOCK_FAIL_EVENT="$LIMIT" MOCK_VERDICT=SHIP cr_start rev-fb-0004
  assert_success
  assert_output --partial 'nosuch (unknown reviewer: nosuch'
  assert_equal "$(status_of rev-fb-0004 reviewer round-2)" claude
}

@test "fallback: an invalid round with a usage-limit error falls back" {
  # The claude mock reports the limit as an error result but exits 0: no verdict.
  REX_PAIR_REVIEWER=claude REX_PAIR_FALLBACK=codex MOCK_EXIT=0 MOCK_IS_ERROR="$LIMIT" cr_start rev-fb-0005
  assert_equal "$(status_of rev-fb-0005 outcome round-1)" invalid
  assert_equal "$(status_of rev-fb-0005 'fallback.reviewer' round-1)" codex
  assert_equal "$(status_of rev-fb-0005 reviewer round-2)" codex
}

@test "wait: a rerun that never starts is reported; one that exists is followed, whoever ran it" {
  fake_round rev-fb-0006 1 failed ""
  rd="$(run_dir rev-fb-0006)"
  jq '.reviewer = "codex" | .fallback = {reviewer: "claude", next: 2}' "$rd/round-1.status.json" >"$rd/x" && mv "$rd/x" "$rd/round-1.status.json"
  cr_wait --run rev-fb-0006 --round 1
  assert_failure
  assert_line 'fallback: round 1 failed on codex (usage limit); round 2 runs on claude'
  assert_line --partial 'round-2 did not start'
  # Someone ran it by hand, on another reviewer.
  fake_round rev-fb-0006 2 ok SHIP
  jq '.reviewer = "agy"' "$rd/round-2.status.json" >"$rd/x" && mv "$rd/x" "$rd/round-2.status.json"
  cr_wait --run rev-fb-0006 --round 1
  assert_success
  assert_line 'reviewer: agy'
  assert_line 'verdict: SHIP'
}

@test "wait: names and reasons from a status file can't drive the terminal" {
  fake_round rev-fb-0007 1 failed ""
  s="$(run_dir rev-fb-0007)/round-1.status.json"
  jq '.fallback_exhausted = [{reviewer: "x\u001b[31m", why: "sign-in"}, {reviewer: "codex", why: "unavailable", detail: "a\u001b[31mb\nc"}]' "$s" >"$s.new" &&
    mv "$s.new" "$s"
  cr_wait --run rev-fb-0007 --round 1
  assert_line 'fallback: no reviewer can run: codex (a[31mbc)'
}

@test "status: each item names the reviewer that ran it" {
  MOCK_VERDICT=HOLD cr_start rev-st-0001
  MOCK_VERDICT=HOLD cr_switch rev-st-0001 claude
  run "$CR" status --json
  assert_success
  assert_equal "$(printf '%s' "$output" | jq -r '.[0].item.reviewer')" claude
  assert_equal "$(printf '%s' "$output" | jq -r '.[0].reviewer')" claude
  run "$CR" status
  assert_output --partial 'rev-st-0001  claude  round 2 HOLD'
}

# ---- A chain of limits --------------------------------------------------------------------
# The mock agy fails with MOCK_RESULT_ERROR.

@test "chain: agy, then codex, then claude, in one review; with all at a limit the next waits" {
  export REX_PAIR_REVIEWER=agy REX_PAIR_FALLBACK=codex,claude
  MOCK_VERDICT=HOLD cr_start rev-ch-0001
  assert_success
  MOCK_RESULT_ERROR="$LIMIT" MOCK_FAIL_EVENT="$LIMIT" MOCK_IS_ERROR="$LIMIT" cr_round rev-ch-0001
  assert_failure
  assert_output --partial 'fallback usage limit on agy: rerunning as round 3 on codex'
  assert_output --partial 'fallback usage limit on codex: rerunning as round 4 on claude'
  assert_output --partial 'fallback usage limit on claude; nobody else can run now, so round 5 waits'
  assert_output --partial 'every reviewer that can run is at its usage limit: agy (usage limit until '
  for n in 2 3 4; do assert_equal "$(status_of rev-ch-0001 outcome "round-$n")" failed; done
  assert [ ! -e "$(run_dir rev-ch-0001)/round-5.status.json" ]
  assert_equal "$(runjson rev-ch-0001 '[.switches[] | "\(.from)>\(.to)@\(.before)"] | join(" ")')" \
    'agy>codex@round-3 codex>claude@round-4'
  # wait follows every hop.
  cr_wait --run rev-ch-0001 --round 2
  assert_failure
  assert_line 'fallback: round 2 failed on agy (usage limit); round 3 runs on codex'
  assert_line 'fallback: round 3 failed on codex (usage limit); round 4 runs on claude'
  assert_line 'fallback: round 4 failed on claude (usage limit); round 5 waits for a reviewer'
  # summary names every switch.
  run "$CR" summary --run rev-ch-0001 -- "$PLAN"
  assert_success
  assert_output --partial 'Reviewer: agy, then codex from round 3 (usage limit), then claude from round 4 (usage limit).'
}

# agy-claude: agy on its other quota.
@test "chain: a Gemini limit on agy moves the review to agy-claude, on a Claude model" {
  export REX_PAIR_REVIEWER=agy REX_PAIR_FALLBACK=agy-claude,codex,claude REX_PAIR_AGY_MODEL=gemini-4-neon-medium
  MOCK_VERDICT=HOLD cr_start rev-ch-agc1
  assert_success
  MOCK_RESULT_ERROR="$LIMIT" MOCK_ERROR_MODEL=gemini-4-neon-medium MOCK_VERDICT=SHIP cr_round rev-ch-agc1
  assert_success
  assert_output --partial 'fallback usage limit on agy: rerunning as round 3 on agy-claude'
  assert_equal "$(status_of rev-ch-agc1 reviewer round-3)" agy-claude
  assert_equal "$(status_of rev-ch-agc1 model round-3)" claude-opus-5-5-medium
  assert_equal "$(status_of rev-ch-agc1 verdict round-3)" SHIP
  # The third agy call is agy-claude's, on the Claude model.
  run awk '/^--- call$/ { c++ } c == 3 && /^arg=/ { sub(/^arg=/, ""); print }' "$MOCK_LOG"
  assert_line claude-opus-5-5-medium
  refute_line gemini-4-neon-medium
}

@test "chain: agy-claude is skipped when agy doesn't list its model" {
  export REX_PAIR_REVIEWER=agy REX_PAIR_FALLBACK=agy-claude,codex,claude
  MOCK_MODELS=gemini-4-neon-medium MOCK_RESULT_ERROR="$LIMIT" MOCK_VERDICT=SHIP cr_start rev-ch-agc3
  assert_success
  assert_output --partial "agy-claude (REX_PAIR_AGY_CLAUDE_MODEL is claude-opus-5-5-medium, which agy doesn't list"
  assert_equal "$(status_of rev-ch-agc3 reviewer round-2)" codex
}

@test "chain: an audit walks the order too, keeping its base" {
  export REX_PAIR_REVIEWER=agy REX_PAIR_FALLBACK=codex,claude
  MOCK_VERDICT=SHIP cr_start rev-ch-0004
  base="$(git -C "$TREPO" rev-parse HEAD)"
  printf 'change\n' >>"$TREPO/file.txt"
  MOCK_RESULT_ERROR="$LIMIT" MOCK_FAIL_EVENT="$LIMIT" MOCK_VERDICT=SHIP cr_diff rev-ch-0004 "$PLAN" --base "$base"
  assert_success
  assert_equal "$(status_of rev-ch-0004 reviewer diff-2)" codex
  assert_equal "$(status_of rev-ch-0004 reviewer diff-3)" claude
  assert_equal "$(status_of rev-ch-0004 base_commit diff-3)" "$base"
  cr_wait --run rev-ch-0004 --audit 1
  assert_success
  assert_line 'fallback: audit 2 failed on codex (usage limit); audit 3 runs on claude'
  assert_line 'reviewer: claude'
}
