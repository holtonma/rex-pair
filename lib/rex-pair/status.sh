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

# One review's JSON record, or nothing (return 1) if it has no readable current review.
status_record() { # PLANDIR NOW-EPOCH
  local pd="$1" now="$2" run rd plan reviewer repo nr nd pre="" kind="" n=0 s
  local item=null alive=null gate reason code
  run="$(head -n 1 "$pd/current" 2>/dev/null)"
  printf '%s' "$run" | grep -Eq '^[a-z0-9-]{8,64}$' || return 1
  rd="$pd/runs/$run"
  jq -e 'type == "object"' "$rd/run.json" >/dev/null 2>&1 || return 1
  plan="$(jq -r '.plan // ""' "$rd/run.json")"
  reviewer="$(jq -r '.reviewer // ""' "$rd/run.json")"
  repo="$(jq -r '.repo // ""' "$rd/run.json")"

  # The latest item: the later-started of the last round and the last audit.
  nr="$(status_last "$rd" round)"
  nd="$(status_last "$rd" diff)"
  if [ "$nr" -gt 0 ]; then pre="$rd/round-$nr" kind=round n="$nr"; fi
  if [ "$nd" -gt 0 ]; then
    local sr sd
    sr="$(jq -r '.started_at // ""' "$rd/round-$nr.status.json" 2>/dev/null)"
    sd="$(jq -r '.started_at // ""' "$rd/diff-$nd.status.json" 2>/dev/null)"
    # ISO 8601 UTC times sort as strings.
    if [ "$nr" -eq 0 ] || [ ! "$sd" \< "$sr" ]; then pre="$rd/diff-$nd" kind=audit n="$nd"; fi
  fi
  if [ -n "$pre" ]; then
    s="$pre.status.json"
    if jq -e 'type == "object"' "$s" >/dev/null 2>&1; then
      if [ "$(jq -r '.outcome' "$s")" = running ]; then
        alive=false
        id_alive "$(round_runner_id "$pre")" && alive=true
      fi
      item="$(jq -c --arg kind "$kind" --argjson alive "$alive" \
        '{kind: $kind, n: .round, outcome: .outcome, verdict: .verdict,
          started_at: .started_at, finished_at: .finished_at, runner_alive: $alive}' "$s")"
    else
      item="$(jq -cn --arg kind "$kind" --argjson n "$n" \
        '{kind: $kind, n: $n, outcome: "unreadable", verdict: null, started_at: null,
          finished_at: null, runner_alive: null}')"
    fi
  fi

  # The gate's own decision, in a subshell: check_plan exits.
  reason="$( (check_plan "$plan") 2>&1 </dev/null)"
  code=$?
  if [ "$code" = 0 ]; then gate=open reason=""; else gate=blocked reason="$(printf '%s\n' "$reason" | head -n 1)"; fi

  jq -cn --arg plan "$plan" --arg run "$run" --arg reviewer "$reviewer" --arg repo "$repo" \
    --argjson item "$item" --argjson now "$now" --arg gate "$gate" --arg reason "$reason" \
    '{plan: $plan, plan_name: ($plan | split("/") | last), run: $run, reviewer: $reviewer,
      repo: $repo, item: $item,
      age_s: (if $item == null then null
              else (($item.finished_at // $item.started_at) as $t
                    | if $t == null then null
                      else ($now - ($t | fromdateiso8601)) | if . < 0 then 0 else . end end)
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
    (if .item == null then "no rounds yet"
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
    "\(.plan_name | clean)  \(.run | clean)  \(.reviewer | clean)  \($state)  gate: \($gate)"'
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
