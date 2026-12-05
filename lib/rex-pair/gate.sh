# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# The ExitPlanMode gate. Exit 0 lets the plan through; exit 2 blocks it, with the reason
# on stderr (Claude Code shows it to Claude). It fails closed: anything other than an
# approved, unchanged plan blocks.
#
# It opens when the latest completed round of the plan's current review said SHIP for
# the plan's exact current text, or after MAX_ROUNDS completed rounds (so a standing
# disagreement goes to the user instead of looping), or when `skip` was run for the
# plan's exact current text (or, while no review exists, for the plan itself).
#
# The reason on stderr never mentions `skip`. In hook mode, once the plan is known, the
# skip command goes to the user only: a JSON systemMessage on stdout, which Claude Code
# shows the user but not the model (seen on 2.1.336, not documented: on a version that
# drops it, the user just doesn't get the hint; the block is the same).

MAX_ROUNDS=4
# Set only by this file, never taken from the environment.
GATE_HOOK=""          # 1 while answering the ExitPlanMode hook
GATE_PLAN=""          # the resolved plan, once known: only then is the skip hint offered
GATE_SIMULATE_EDIT="" # 1 in check --dry-run's "if edited" pass

block() {
  printf '%s\n' "$*" >&2
  if [ "$GATE_HOOK" = 1 ] && [ -n "$GATE_PLAN" ]; then
    jq -cn --arg m "rex-pair: to let this plan through without the reviewer's SHIP, run this in a terminal (not with !, so Claude doesn't see it): $(cmd_for skip)" \
      '{systemMessage: $m}' 2>/dev/null
  fi
  exit 2
}

# The SHA the gate compares: the plan's, or in a dry run's "if edited" pass, that of the
# plan plus one line, as if it had been changed.
gate_sha() {
  if [ "$GATE_SIMULATE_EDIT" = 1 ]; then
    { cat "$REAL" && printf '\n<!-- rex-pair dry-run edit -->\n'; } | sha_stdin
  else
    sha_file "$REAL"
  fi
}

check_plan() {
  need_basics
  [ -f "$1" ] || block "rex-pair review: the plan file is missing: $1"
  resolve_plan "$1"
  GATE_PLAN="$REAL"
  local sha run rd last pre outcome verdict psha oks
  sha="$(gate_sha)"
  run="$(current_run)"
  rd="$PLANDIR/runs/$run"
  if [ -n "$run" ] && [ -d "$rd" ]; then
    [ -f "$rd/skip-$sha" ] && exit 0
  else
    # No review yet: a skip of the plan itself counts, for its exact text. A review started
    # later has its own skips, so this one never outlives it.
    [ -f "$PLANDIR/skip-$sha" ] && exit 0
  fi
  [ -n "$run" ] && [ -f "$rd/run.json" ] ||
    block "rex-pair review: no review of this plan yet. Run round 1: $(cmd_for review --start --run '<ID>')"
  jq -e . "$rd/run.json" >/dev/null 2>&1 ||
    block "rex-pair review: $rd/run.json cannot be read. Fix it, or ask the user."
  last=0
  while [ -e "$rd/round-$((last + 1)).status.json" ]; do last=$((last + 1)); done
  [ "$last" -gt 0 ] || block "rex-pair review: review $run has no rounds yet."
  pre="$rd/round-$last"
  outcome="$(jq -r '.outcome' "$pre.status.json" 2>/dev/null)" ||
    block "rex-pair review: $pre.status.json cannot be read. Run another round."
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
  # After MAX_ROUNDS a person decides at the approval dialog. In greenlight nobody is
  # there, so only SHIP opens the gate.
  if [ "${REX_PAIR_GREENLIGHT:-}" = 1 ]; then
    block "rex-pair review: round $last says VERDICT: HOLD, and greenlight needs the reviewer's SHIP. Check its findings in $pre.review.md, fold the valid ones into the plan, and run the next round (up to 8): $(cmd_for review --run "$run")"
  fi
  oks="$(cat "$rd"/round-*.status.json 2>/dev/null | jq -s '[.[] | select(.outcome == "ok")] | length')"
  [ "${oks:-0}" -ge "$MAX_ROUNDS" ] && exit 0
  block "rex-pair review: round $last says VERDICT: HOLD. Check its findings in $pre.review.md, fold the valid ones into the plan, and run the next round: $(cmd_for review --run "$run")"
}

# Greenlight's strict check, for approving a plan with nobody at the dialog: the latest
# round of the current review finished ok, said SHIP, and reviewed the plan's exact text.
# Never a skip, never the round count: those are for a person to decide.
approve_ship() { # PLAN
  (
    resolve_plan "$1"
    sha="$(sha_file "$REAL")"
    run="$(current_run)"
    case "$run" in '' | *[!a-z0-9-]*) exit 1 ;; esac
    rd="$PLANDIR/runs/$run"
    last=0
    while [ -e "$rd/round-$((last + 1)).status.json" ]; do last=$((last + 1)); done
    [ "$last" -gt 0 ] || exit 1
    jq -e --arg sha "$sha" '.outcome == "ok" and .verdict == "SHIP" and .plan_sha == $sha' \
      "$rd/round-$last.status.json" >/dev/null
  ) >/dev/null 2>&1
}

# Claude Code's PermissionRequest hook, in greenlight only: approve EnterPlanMode, and
# ExitPlanMode when approve_ship passes, so an unattended session doesn't wait at a
# dialog. In every other case print nothing, so the normal dialog shows. Always exit 0.
approve_hook() {
  [ "${REX_PAIR:-}" = 1 ] && [ "${REX_PAIR_GREENLIGHT:-}" = 1 ] || exit 0
  command -v jq >/dev/null 2>&1 || exit 0
  local input tool plan ti
  input="$(cat)"
  tool="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)" || exit 0
  case "$tool" in
    EnterPlanMode) ;;
    ExitPlanMode)
      plan="$(printf '%s' "$input" | jq -r '.tool_input.planFilePath // empty' 2>/dev/null)"
      [ -n "$plan" ] && approve_ship "$plan" || exit 0
      ;;
    *) exit 0 ;;
  esac
  ti="$(printf '%s' "$input" | jq -c '.tool_input // {} | if type == "object" then . else {} end' 2>/dev/null)" || exit 0
  jq -cn --argjson input "$ti" \
    '{hookSpecificOutput: {hookEventName: "PermissionRequest", decision: {behavior: "allow", updatedInput: $input}}}' 2>/dev/null
  exit 0
}

check_hook() {
  command -v jq >/dev/null 2>&1 ||
    block "rex-pair review is on, but jq is missing. Install jq, or restart Claude without REX_PAIR=1."
  local input plan
  input="$(cat)"
  plan="$(printf '%s' "$input" | jq -r '.tool_input.planFilePath // empty' 2>/dev/null)"
  [ -n "$plan" ] ||
    block "rex-pair review is on, but this Claude Code version doesn't give the hook the plan path. Update Claude Code, or restart Claude without REX_PAIR=1."
  GATE_HOOK=1
  check_plan "$plan"
}

# check --dry-run: the gate's decision for the plan as it is, and as if it had been edited.
# Changes nothing. Exit: the current decision (0 open, 2 blocked), or 3 if an edited plan
# would get through, which would be a bug.
check_dry_run() {
  local now now_code edited edited_code
  now="$( (check_plan "$1") 2>&1)"
  now_code=$?
  edited="$( (GATE_SIMULATE_EDIT=1 && check_plan "$1") 2>&1)"
  edited_code=$?
  printf 'rex-pair check --dry-run (nothing is changed)\n'
  if [ "$now_code" = 0 ]; then printf '  as it is:  open\n'; else printf '  as it is:  blocked: %s\n' "$now"; fi
  if [ "$edited_code" = 0 ]; then
    printf '  if edited: OPEN. The gate would let an edited plan through; please report this.\n'
    return 3
  fi
  printf '  if edited: blocked: %s\n' "$edited"
  [ "$now_code" = 0 ] && return 0
  return 2
}
