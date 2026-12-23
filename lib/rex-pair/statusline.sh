# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair. `rex-pair statusline`: one line for Claude Code's status line,
# about the review that belongs to this Claude session. Claude Code sends a JSON object on
# stdin (session_id, workspace.current_dir, workspace.project_dir). Read-only, silent on
# any problem, and its cost doesn't grow with the review history.

SL_PD="" SL_MATCH="" SL_REC=""

# The three input fields, one per line, with line breaks and NULs removed. Bad or missing
# input gives empty fields. Stdin that is a terminal (run by hand) counts as no input.
statusline_input() {
  local input=""
  [ -t 0 ] || input="$(cat)"
  printf '%s' "$input" | jq -r '
    def s: if type == "string" then gsub("[\u0000\n\r]"; "") else "" end;
    if type == "object" then . else {} end
    | (.session_id | s), ((.workspace.current_dir // .cwd) | s), (.workspace.project_dir | s)' 2>/dev/null ||
    printf '\n\n\n'
}

# Find the review for this session: SL_PD (its plan folder), SL_MATCH (session|repo) and
# SL_REC (its status record). A candidate whose record can't be built is skipped, never
# chosen, so one broken folder can't hide another.
statusline_pick() { # SESSION-ID CURRENT-DIR PROJECT-DIR NOW
  local sid="$1" now="$4" p pd r1="" r2="" root rd run repo n=0 m
  # 1. The session's own plan: Claude Code names plan files <words>-of-<session_id>.md.
  #    The id is checked to hold no glob characters before it goes into the pattern.
  case "$sid" in '' | *[!A-Za-z0-9-]*) sid="" ;; esac
  [ "${#sid}" -ge 8 ] && [ "${#sid}" -le 64 ] || sid=""
  if [ -n "$sid" ]; then
    for p in "$PLANS_ROOT"/*"$sid"*.md; do
      [ -f "$p" ] || continue
      pd="$(resolve_plan "$p" && printf '%s' "$PLANDIR")" || continue
      [ -f "$pd/current" ] || continue
      SL_REC="$(status_record "$pd" "$now")" || continue
      SL_PD="$pd" SL_MATCH=session
      return 0
    done
  fi

  # 2. The newest review of this repo, from one listing of every run folder, newest first.
  #    A run folder's mtime moves whenever a file in it is published, so it is the run's
  #    last activity. Only the 20 newest are read.
  [ -n "$2" ] && r1="$(cd -P "$2" 2>/dev/null && pwd -P)"
  [ -n "$3" ] && r2="$(cd -P "$3" 2>/dev/null && pwd -P)"
  [ -n "$r1$r2" ] || return 1
  root="$(cd -P "$PLANS_ROOT" 2>/dev/null && pwd -P)" || return 1
  while IFS= read -r rd; do
    n=$((n + 1))
    [ "$n" -le 20 ] || break
    rd="${rd%/}"
    pd="${rd%/runs/*}"
    run="${rd##*/}"
    [ "$(head -n 1 "$pd/current" 2>/dev/null)" = "$run" ] || continue
    repo="$(jq -r '.repo // "" | strings' "$rd/run.json" 2>/dev/null)" || continue
    [ -n "$repo" ] || continue
    [ "$repo" = "$r1" ] || [ "$repo" = "$r2" ] || continue
    # Fresh: active in the last 12 hours, or still running. That is checked with cheap
    # reads first, so an expired review costs no gate check; it is passed over, and an older
    # review that is still running can still be found.
    m="$(file_mtime "$rd")"
    if [ $((now - ${m:-0})) -gt 43200 ] && ! statusline_running "$rd"; then
      continue
    fi
    SL_REC="$(status_record "$pd" "$now")" || continue
    SL_PD="$pd" SL_MATCH=repo
    return 0
  done < <(ls -td "$root/$REVIEWS_DIRNAME"/*/runs/*/ 2>/dev/null)
  return 1
}

# Is the run's last round or last audit marked running, or the next one waiting for a limit?
# (Cheap: no gate check.)
statusline_running() { # RUNDIR
  local nr nd f
  nr="$(status_last "$1" round)"
  nd="$(status_last "$1" diff)"
  if limit_waiting "$1" round "$((nr + 1))" || limit_waiting "$1" diff "$((nd + 1))"; then return 0; fi
  for f in "$1/round-$nr.status.json" "$1/diff-$nd.status.json"; do
    [ -f "$f" ] && jq -e '.outcome == "running"' "$f" >/dev/null 2>&1 && return 0
  done
  return 1
}

# The line, from a status record on stdin.
statusline_text() { # MATCH FINDINGS-COUNT
  local g="" y="" r="" z=""
  if [ "${REX_PAIR_COLOR:-auto}" != never ] && [ -z "${NO_COLOR:-}" ]; then
    g=$'\033[32m' y=$'\033[33m' r=$'\033[31m' z=$'\033[0m'
  fi
  jq -r --arg match "$1" --argjson k "${2:-0}" --arg g "$g" --arg y "$y" --arg r "$r" --arg z "$z" '
    def clean: tostring | gsub("[\u0000-\u001f\u007f]"; "");
    def two: tostring | if length < 2 then "0" + . else . end;
    def dur: if . == null then "?" elif . < 60 then "\(.)s"
             elif . < 3600 then "\(. / 60 | floor)m\(. % 60 | two)s"
             else "\(. / 3600 | floor)h\((. / 60 | floor) % 60 | two)m" end;
    (if $match == "repo" then " · " + (.plan_name | clean | .[0:24]) else "" end) as $plan |
    if .waiting then
      "\($y)rex-pair ⏳ \(.waiting.kind) \(.waiting.n) · all at usage limits until \(.waiting.until_epoch | localtime | strftime("%b %d %H:%M"))\($plan)\($z)"
    elif .item == null then "rex-pair · review started\($plan)"
    else .item as $i | "\($i.kind) \($i.n)" as $what |
      if $i.outcome == "running" then
        if $i.runner_alive then "\($y)rex-pair ⏳ \($what) · \(.reviewer | clean) · \(.age_s | dur)\($plan)\($z)"
        else "\($y)rex-pair ⚠ \($what) stalled · rex-pair stop\($plan)\($z)" end
      elif $i.outcome == "unreadable" then "\($y)rex-pair ⚠ \($what) unreadable\($plan)\($z)"
      elif $i.outcome == "ok" and $i.verdict == "SHIP" then
        "\($g)rex-pair ✅ SHIP · \($what) · gate \(if .gate == "open" then "open" else "blocked" end)\($plan)\($z)"
      elif $i.outcome == "ok" and $i.verdict == "HOLD" then
        "\($y)rex-pair ✋ HOLD · \($what)"
        + (if $k == 1 then " · 1 finding" elif $k > 1 then " · \($k) findings" else "" end) + "\($plan)\($z)"
      else
        ({"timeout": "TIMEOUT", "invalid": "INVALID", "abandoned": "ABANDONED"}[$i.outcome] // "FAILED") as $l |
        (if ($i.verdict == "SHIP" or $i.verdict == "HOLD") then " (said \($i.verdict))" else "" end) as $said |
        "\($r)rex-pair ❌ \($what) \($l)\($said)\($plan)\($z)"
      end
    end'
}

statusline_main() {
  need_basics
  local sid cur proj now rec rf k=0
  {
    IFS= read -r sid
    IFS= read -r cur
    IFS= read -r proj
  } < <(statusline_input)
  now="$(date +%s)"
  statusline_pick "${sid:-}" "${cur:-}" "${proj:-}" "$now" || return 0
  rec="$SL_REC"
  # The findings count of a HOLD, from that item's review file.
  rf="$(printf '%s' "$rec" | jq -r 'if .item.outcome == "ok" and .item.verdict == "HOLD"
    then "\(.item.kind | if . == "audit" then "diff" else "round" end)-\(.item.n).review.md" else "" end')"
  [ -n "$rf" ] && k="$(count_findings "$SL_PD/runs/$(head -n 1 "$SL_PD/current")/$rf")"
  case "$k" in '' | *[!0-9]*) k=0 ;; esac
  printf '%s' "$rec" | statusline_text "$SL_MATCH" "$k"
}

cmd_statusline() {
  (statusline_main) 2>/dev/null
  exit 0
}
