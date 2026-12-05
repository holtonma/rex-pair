#!/usr/bin/env bats
# Switching a review's reviewer between rounds (review --reviewer), the note when
# REX_PAIR_REVIEWER disagrees with the run, and the automatic fallback on a usage limit.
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
  # The next round stays on claude and resumes its session.
  : >"$MOCK_LOG"
  printf 'more\n' >>"$PLAN"
  MOCK_VERDICT=HOLD cr_round rev-sw-0001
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

# ---- REX_PAIR_REVIEWER that disagrees with the run ---------------------------------------

@test "REX_PAIR_REVIEWER that differs from the run's reviewer gets one line, not a switch" {
  MOCK_VERDICT=HOLD cr_start rev-sw-0006
  REX_PAIR_REVIEWER=claude MOCK_VERDICT=HOLD cr_round rev-sw-0006
  assert_success
  assert_output --partial 'review rev-sw-0006 uses codex; REX_PAIR_REVIEWER=claude only picks the reviewer at --start. To switch:'
  assert_output --partial "review --run rev-sw-0006 --reviewer 'claude' --"
  assert_equal "$(status_of rev-sw-0006 reviewer round-2)" codex
  assert_equal "$(runjson rev-sw-0006 '.switches // [] | length')" 0
  # The same reviewer: nothing to say.
  REX_PAIR_REVIEWER=codex MOCK_VERDICT=HOLD cr_round rev-sw-0006
  refute_output --partial 'only picks the reviewer'
  # A HOLD from the original reviewer keeps the gate shut, as after the switch below.
  cr_check
  assert_failure
  # After switching away from codex, the pane's inherited REX_PAIR_REVIEWER=codex is quiet.
  MOCK_VERDICT=HOLD cr_switch rev-sw-0006 claude
  REX_PAIR_REVIEWER=codex MOCK_VERDICT=HOLD cr_round rev-sw-0006
  assert_success
  refute_output --partial 'only picks the reviewer'
  assert_equal "$(status_of rev-sw-0006 reviewer round-5)" claude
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

@test "fallback: none when the failure isn't a usage limit, or there is no other reviewer" {
  MOCK_VERDICT=HOLD cr_start rev-fb-0003
  # Not a usage limit.
  REX_PAIR_FALLBACK=claude MOCK_FAIL_EVENT="model overloaded" cr_round rev-fb-0003
  assert_failure
  refute_output --partial 'fallback'
  assert_equal "$(status_of rev-fb-0003 'fallback // "none"' round-2)" none
  # A usage limit, but no fallback set, none, or the same reviewer.
  for fb in '' none codex; do
    REX_PAIR_FALLBACK="$fb" MOCK_FAIL_EVENT="$LIMIT" cr_round rev-fb-0003
    assert_failure
    refute_output --partial 'rerunning'
  done
  assert [ ! -e "$(run_dir rev-fb-0003)/round-6.status.json" ]
  assert_equal "$(runjson rev-fb-0003 .reviewer)" codex
  # An unusable fallback says so, and doesn't switch.
  REX_PAIR_FALLBACK=nosuch MOCK_FAIL_EVENT="$LIMIT" cr_round rev-fb-0003
  assert_failure
  assert_output --partial 'fallback usage limit on codex; fallback nosuch is unavailable: '
  assert_equal "$(status_of rev-fb-0003 'fallback // "none"' round-6)" none
  # A timeout never falls back, whatever it printed.
  REX_PAIR_TIMEOUT=1 MOCK_SLEEP=5 MOCK_STDERR="$LIMIT" REX_PAIR_FALLBACK=claude cr_round rev-fb-0003
  assert_failure
  assert_equal "$(status_of rev-fb-0003 outcome round-7)" timeout
  refute_output --partial 'rerunning'
}

@test "fallback: a limit on the fallback too ends the chain, with no switch back" {
  MOCK_VERDICT=HOLD cr_start rev-fb-0004
  REX_PAIR_FALLBACK=claude MOCK_FAIL_EVENT="$LIMIT" MOCK_IS_ERROR="$LIMIT" cr_round rev-fb-0004
  assert_failure
  assert_equal "$(status_of rev-fb-0004 outcome round-3)" failed
  assert_equal "$(status_of rev-fb-0004 reviewer round-3)" claude
  assert_equal "$(status_of rev-fb-0004 'fallback // "none"' round-3)" none
  assert [ ! -e "$(run_dir rev-fb-0004)/round-4.status.json" ]
  assert_equal "$(runjson rev-fb-0004 '.switches | length')" 1
  cr_wait --run rev-fb-0004 --round 2
  assert_failure
  assert_line 'reviewer: claude'
  assert_line 'outcome: failed'
}

@test "fallback: an invalid round with a usage-limit error falls back" {
  MOCK_VERDICT=HOLD run "$CR" review --start --run rev-fb-0005 --reviewer claude -- "$PLAN"
  assert_success
  # The claude mock reports the limit as an error result but exits 0: no verdict.
  REX_PAIR_FALLBACK=codex MOCK_EXIT=0 MOCK_IS_ERROR="$LIMIT" cr_round rev-fb-0005
  assert_equal "$(status_of rev-fb-0005 outcome round-2)" invalid
  assert_equal "$(status_of rev-fb-0005 'fallback.reviewer' round-2)" codex
  assert_equal "$(status_of rev-fb-0005 reviewer round-3)" codex
}

@test "wait: a fallback round that never starts, or another reviewer's round, isn't reported" {
  fake_round rev-fb-0006 1 failed ""
  rd="$(run_dir rev-fb-0006)"
  jq '.reviewer = "codex" | .fallback = {reviewer: "claude", next: 2}' "$rd/round-1.status.json" >"$rd/x" && mv "$rd/x" "$rd/round-1.status.json"
  REX_PAIR_TEST_FALLBACK_WAIT=2 cr_wait --run rev-fb-0006 --round 1
  assert_failure
  assert_line 'fallback: round 1 failed on codex (usage limit); round 2 runs on claude'
  assert_output --partial 'fallback round-2 on claude did not start'
  # A round 2 by another reviewer is not the fallback.
  fake_round rev-fb-0006 2 ok SHIP
  jq '.reviewer = "codex"' "$rd/round-2.status.json" >"$rd/x" && mv "$rd/x" "$rd/round-2.status.json"
  REX_PAIR_TEST_FALLBACK_WAIT=2 cr_wait --run rev-fb-0006 --round 1
  assert_failure
  assert_output --partial 'did not start'
  refute_line 'verdict: SHIP'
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
