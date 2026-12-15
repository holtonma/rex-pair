# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, REVIEWS_DIRNAME, ...).
# `rex-pair status`: what each plan's current review is doing, and the gate's decision.
# Read-only: it never writes, takes the lock, runs recover, or signals anything. Each
# review becomes one JSON record (status_record); the text lines are rendered from those
# records by jq, so the two outputs can't drift.

# The newest activity in a plan's review folder (the newest status file of its current
# run, else its run.json), as "MTIME<tab>PLANDIR" lines, newest first.
status_plandirs() {
  local pd run m f newest
  for pd in "$PLANS_ROOT/$REVIEWS_DIRNAME"/*/; do
    pd="${pd%/}"
    [ -f "$pd/current" ] || continue
    run="$(head -n 1 "$pd/current" 2>/dev/null)"
    newest="$(file_mtime "$pd/runs/$run/run.json" 2>/dev/null)"
    for f in "$pd/runs/$run"/round-*.status.json "$pd/runs/$run"/diff-*.status.json; do
      [ -f "$f" ] || continue
      m="$(file_mtime "$f")"
      [ "${m:-0}" -gt "${newest:-0}" ] && newest="$m"
    done
    printf '%s\t%s\n' "${newest:-0}" "$pd"
  done | sort -t "$(printf '\t')" -k1,1nr | cut -f2-
}

# The last N of a run's items of one kind (round or diff): prints N, 0 if none.
status_last() { # RUNDIR round|diff
  local n=0
  while [ -e "$1/$2-$((n + 1)).status.json" ]; do n=$((n + 1)); done
  printf '%s' "$n"
}

# A status file is readable when it is an object whose outcome is a string.
status_readable() { jq -e 'type == "object" and (.outcome | type == "string")' "$1" >/dev/null 2>&1; }

# Which of a round (PRE1) and an audit (PRE2) is the latest? Returns 0 for the round.
# They never run at once (the lock), but times have one-second precision, so a tie on
# started_at is broken by: running, then finished_at, then the status file's mtime. An
# unreadable one always wins, so a problem is never hidden behind an older result. On a
# full tie, the audit.
status_pick() { # PRE1 PRE2
  local a="$1.status.json" b="$2.status.json" ka kb
  status_readable "$a" || return 0
  status_readable "$b" || return 1
  ka="$(jq -r '[(.started_at // "" | tostring), (if .outcome == "running" then "1" else "0" end),
               (.finished_at // "" | tostring)] | join("|")' "$a")|$(file_mtime "$a")"
  kb="$(jq -r '[(.started_at // "" | tostring), (if .outcome == "running" then "1" else "0" end),
               (.finished_at // "" | tostring)] | join("|")' "$b")|$(file_mtime "$b")"
  [ "$ka" \> "$kb" ]
}

# One item's JSON. N comes from the file name, never from the file. Fields of the wrong
# type become null; an unreadable file becomes outcome "unreadable".
status_item() { # PRE round|audit N
  local s="$1.status.json" alive=null
  if ! status_readable "$s"; then
    jq -cn --arg kind "$2" --argjson n "$3" \
      '{kind: $kind, n: $n, outcome: "unreadable", verdict: null, started_at: null,
        finished_at: null, runner_alive: null}'
    return 0
  fi
  if [ "$(jq -r '.outcome' "$s")" = running ]; then
    alive=false
    id_alive "$(round_runner_id "$1")" && alive=true
  fi
  jq -c --arg kind "$2" --argjson n "$3" --argjson alive "$alive" \
    'def str: if type == "string" then . else null end;
     {kind: $kind, n: $n, outcome: .outcome, verdict: (.verdict | str), reviewer: (.reviewer | str),
      started_at: (.started_at | str), finished_at: (.finished_at | str), runner_alive: $alive}' "$s"
}

# One review's JSON record, or nothing (return 1) if it has no readable current review.
status_record() { # PLANDIR NOW-EPOCH
  local pd="$1" now="$2" run rd plan reviewer repo nr nd
  local item=null waiting=null gate reason code
  run="$(head -n 1 "$pd/current" 2>/dev/null)"
  printf '%s' "$run" | grep -Eq '^[a-z0-9-]{8,64}$' || return 1
  rd="$pd/runs/$run"
  jq -e 'type == "object"' "$rd/run.json" >/dev/null 2>&1 || return 1
  plan="$(jq -r '.plan // ""' "$rd/run.json")"
  reviewer="$(jq -r '.reviewer // ""' "$rd/run.json")"
  repo="$(jq -r '.repo // ""' "$rd/run.json")"

  # The latest item of the last round and the last audit (see status_pick).
  nr="$(status_last "$rd" round)"
  nd="$(status_last "$rd" diff)"
  if [ "$nr" -gt 0 ] && [ "$nd" -gt 0 ]; then
    if status_pick "$rd/round-$nr" "$rd/diff-$nd"; then
      item="$(status_item "$rd/round-$nr" round "$nr")"
    else
      item="$(status_item "$rd/diff-$nd" audit "$nd")"
    fi
  elif [ "$nr" -gt 0 ]; then
    item="$(status_item "$rd/round-$nr" round "$nr")"
  elif [ "$nd" -gt 0 ]; then
    item="$(status_item "$rd/diff-$nd" audit "$nd")"
  fi

  # Waiting for a usage limit to reset, when the pane that does so is alive.
  if limit_waiting "$rd" round "$((nr + 1))" || limit_waiting "$rd" diff "$((nd + 1))"; then
    waiting="$(jq -c '{kind: (if .kind == "diff" then "audit" else "round" end), n: .n, until_epoch: .until_epoch}' "$rd/limit-wait.json")"
  fi

  # The gate's own decision, in a subshell: check_plan exits.
  reason="$( (check_plan "$plan") 2>&1 </dev/null)"
  code=$?
  if [ "$code" = 0 ]; then gate=open reason=""; else gate=blocked reason="$(printf '%s\n' "$reason" | head -n 1)"; fi

  jq -cn --arg plan "$plan" --arg run "$run" --arg reviewer "$reviewer" --arg repo "$repo" \
    --argjson item "$item" --argjson waiting "${waiting:-null}" --argjson now "$now" --arg gate "$gate" --arg reason "$reason" \
    '{plan: $plan, plan_name: ($plan | split("/") | last), run: $run, reviewer: $reviewer,
      repo: $repo, item: $item, waiting: $waiting,
      age_s: (if $item == null then null
              else (($item.finished_at // $item.started_at) as $t
                    | if $t == null then null
                      else (try ($now - ($t | fromdateiso8601)) catch null)
                           | if . == null then null elif . < 0 then 0 else . end end)
              end),
      gate: $gate, gate_reason: (if $reason == "" then null else $reason end)}'
}

# The text lines, from an array of records on stdin. Control characters are stripped from
# everything that came from files, so a crafted name can't drive the terminal.
status_text() {
  jq -r '
    def clean: tostring | gsub("[\u0000-\u001f\u007f]"; "");
    def dur: if . == null then "?" elif . < 60 then "\(.)s" elif . < 3600 then "\(. / 60 | floor)m"
             elif . < 86400 then "\(. / 3600 | floor)h" else "\(. / 86400 | floor)d" end;
    .[] |
    (if .waiting then "\(.waiting.kind) \(.waiting.n) waits for a usage limit until \(.waiting.until_epoch | localtime | strftime("%Y-%m-%d %H:%M"))"
     elif .item == null then "no rounds yet"
     else .item as $i | "\($i.kind) \($i.n)" as $what |
       if $i.outcome == "running" then
         if $i.runner_alive then "\($what) running \(.age_s | dur)"
         else "\($what) running (runner gone: rex-pair stop)" end
       elif $i.outcome == "unreadable" then "\($what) unreadable"
       elif $i.outcome == "ok" then "\($what) \($i.verdict | clean)  \(.age_s | dur) ago"
       else "\($what) \($i.outcome | clean)"
            + (if $i.verdict then " (said \($i.verdict | clean))" else "" end)
            + "  \(.age_s | dur) ago"
       end
     end) as $state |
    (if .gate == "open" then "open"
     elif (.gate_reason // "" | test("the plan file is missing")) then "plan missing"
     else "blocked" end) as $gate |
    ((.item.reviewer // null) // .reviewer) as $who |
    "\(.plan_name | clean)  \(.run | clean)  \($who | clean)  \($state)  gate: \($gate)" | clean'
}

cmd_status() {
  need_basics
  local json=0 limit=10 plan="" now pd rec count=0 recs
  while [ $# -gt 0 ]; do
    case "$1" in
      --json) json=1 ;;
      --limit)
        [ $# -ge 2 ] || die "--limit needs a number."
        limit="$2"
        shift
        ;;
      --)
        shift
        [ $# -le 1 ] || die "status takes one plan."
        plan="${1:-}"
        [ -n "$plan" ] || die "no plan given after --."
        break
        ;;
      *) die "unknown option for status: $1 (see --help)" ;;
    esac
    shift
  done
  case "$limit" in '' | *[!0-9]* | 0*) die "--limit must be a positive number: $limit" ;; esac
  [ "${#limit}" -le 6 ] || die "--limit is too large (at most 999999): $limit"
  now="$(date +%s)"
  recs=""
  if [ -n "$plan" ]; then
    resolve_plan "$plan"
    recs="$(status_record "$PLANDIR" "$now")" || {
      printf 'rex-pair: no review of this plan yet.\n' >&2
      exit 1
    }
  else
    while IFS= read -r pd; do
      [ "$count" -lt "$limit" ] || break
      if rec="$(status_record "$pd" "$now")"; then
        recs="$recs$rec
"
        count=$((count + 1))
      fi
    done < <(status_plandirs)
  fi
  if [ "$json" = 1 ]; then
    printf '%s' "$recs" | jq -s .
  elif [ -n "$recs" ]; then
    printf '%s' "$recs" | jq -s . | status_text
  else
    printf 'rex-pair: no reviews yet.\n'
  fi
}
