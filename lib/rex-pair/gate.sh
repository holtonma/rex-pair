# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# The ExitPlanMode gate. Exit 0 lets the plan through; exit 2 blocks it, with the reason
# on stderr (Claude Code shows it to Claude). It fails closed: anything other than an
# approved, unchanged plan blocks.
#
# It opens when the latest completed round of the plan's current review said SHIP for
# the plan's exact current text, or after MAX_ROUNDS completed rounds (so a standing
# disagreement goes to the user instead of looping), or when `skip` was run for the
# plan's exact current text.

MAX_ROUNDS=4

block() {
  printf '%s\n' "$*" >&2
  exit 2
}

check_plan() {
  need_basics
  [ -f "$1" ] || block "rex-pair review: the plan file is missing: $1"
  resolve_plan "$1"
  local sha run rd last pre outcome verdict psha oks
  sha="$(sha_file "$REAL")"
  run="$(current_run)"
  rd="$PLANDIR/runs/$run"
  if [ -n "$run" ] && [ -f "$rd/skip-$sha" ]; then exit 0; fi
  [ -n "$run" ] && [ -f "$rd/run.json" ] ||
    block "rex-pair review: no review of this plan yet. Run round 1: $(cmd_for review --start --run '<ID>') (or skip: ! $(cmd_for skip))"
  jq -e . "$rd/run.json" >/dev/null 2>&1 ||
    block "rex-pair review: $rd/run.json cannot be read. Fix it, or skip: ! $(cmd_for skip)"
  last=0
  while [ -e "$rd/round-$((last + 1)).status.json" ]; do last=$((last + 1)); done
  [ "$last" -gt 0 ] || block "rex-pair review: review $run has no rounds yet."
  pre="$rd/round-$last"
  outcome="$(jq -r '.outcome' "$pre.status.json" 2>/dev/null)" ||
    block "rex-pair review: $pre.status.json cannot be read. Run another round, or skip."
  case "$outcome" in
    ok) ;;
    running) block "rex-pair review: round $last is still running. Wait for $pre.status.json." ;;
    *) block "rex-pair review: round $last ended $outcome ($(jq -r '(.error // .stderr_tail // "") | .[0:300]' "$pre.status.json")). Run another round, or ask the user." ;;
  esac
  psha="$(jq -r '.plan_sha' "$pre.status.json")"
  verdict="$(jq -r '.verdict' "$pre.status.json")"
  [ "$psha" = "$sha" ] ||
    block "rex-pair review: the plan changed after round $last was reviewed. Run another round: $(cmd_for review --run "$run")"
  [ "$verdict" = SHIP ] && exit 0
  oks="$(cat "$rd"/round-*.status.json 2>/dev/null | jq -s '[.[] | select(.outcome == "ok")] | length')"
  [ "${oks:-0}" -ge "$MAX_ROUNDS" ] && exit 0
  block "rex-pair review: round $last says VERDICT: HOLD. Check its findings in $pre.review.md, fold the valid ones into the plan, and run the next round: $(cmd_for review --run "$run")"
}

check_hook() {
  command -v jq >/dev/null 2>&1 ||
    block "rex-pair review is on, but jq is missing. Install jq, or restart Claude without REX_PAIR=1."
  local input plan
  input="$(cat)"
  plan="$(printf '%s' "$input" | jq -r '.tool_input.planFilePath // empty' 2>/dev/null)"
  [ -n "$plan" ] ||
    block "rex-pair review is on, but this Claude Code version doesn't give the hook the plan path. Update Claude Code, or restart Claude without REX_PAIR=1."
  check_plan "$plan"
}
