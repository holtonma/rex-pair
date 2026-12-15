# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANDIR, REAL, ...).
# `rex-pair summary`: one review's rounds and audits as Markdown for a PR description, or
# as the JSON record that Markdown is built from. Read-only, like status: it never writes,
# takes the lock, runs recover or signals anything.
#
# Everything that came from a file is checked or quoted before it reaches the output:
# names and commits against a pattern, results from a fixed list, and review text (finding
# headlines) as inline code spans, inside which GitHub turns nothing into a mention, a link
# or markup. All of it is built in jq, from --arg and files.

SUMMARY_MAX=20

# jq definitions shared by the record and the Markdown.
# shellcheck disable=SC2016 # jq's own variables
SUMMARY_JQ_DEFS='
def name: if type == "string" and test("^[a-z0-9-]{1,32}$") then . else "?" end;
def commit: if type == "string" and test("^[0-9a-f]{7,64}$") then .[0:12] else null end;
def model: if type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._:/-]{0,79}$") then . else null end;
def effort: if . == "low" or . == "medium" or . == "high" or . == "xhigh" or . == "max" then . else null end;
def clean:
  gsub("\t"; " ")
  | gsub("[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]"; "");
def headline:
  clean
  | sub("^#+\\s+"; "")
  | [splits("`")] | to_entries | map(if .key % 2 == 0 then .value | gsub("\\*\\*"; "") else .value end)
  | join("`")
  | sub("^\\s*([0-9]+[.)]|[-*])\\s+"; "")
  | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "")
  | if length > 160 then .[0:160] + "…" else . end;
def codespan:
  ([scan("`+") | length] | max // 0) as $n | ("`" * ($n + 1)) as $f
  | (if test("^`|`$") then " " + . + " " else . end) as $t | $f + $t + $f;
'

# One round's or audit's JSON. N comes from the file name, never from the file.
summary_item() { # RUNDIR round|diff N
  local pre="$1/$2-$3" s="$1/$2-$3.status.json" heads='[]' review=false outcome="" verdict="" label
  if [ -f "$pre.review.md" ]; then
    review=true
    heads="$(finding_headlines "$pre.review.md" |
      jq -R -s -c "$SUMMARY_JQ_DEFS"'split("\n") | map(select(length > 0) | headline | select(length > 0))')"
  fi
  if status_readable "$s"; then
    outcome="$(jq -r '.outcome' "$s")"
    verdict="$(jq -r '.verdict // "" | tostring' "$s")"
    case "$verdict" in SHIP | HOLD) ;; *) verdict="" ;; esac
    case "$outcome" in
      running) label=running ;;
      ok | failed | timeout | invalid | abandoned) label="$(outcome_label "$outcome" "$verdict")" ;;
      *) outcome=unknown label=unknown ;;
    esac
  else
    s=/dev/null outcome=unreadable label=unreadable
  fi
  jq -n -c --arg kind "$2" --argjson n "$3" --arg outcome "$outcome" --arg verdict "$verdict" \
    --arg label "$label" --argjson review "$review" --argjson heads "$heads" \
    --argjson max "$SUMMARY_MAX" --slurpfile st "$s" "$SUMMARY_JQ_DEFS"'
    ($st[0] // {} | if type == "object" then . else {} end) as $s |
    {kind: (if $kind == "diff" then "audit" else "round" end), n: $n,
     reviewer: ($s.reviewer | name), model: ($s.model | model), effort: ($s.effort | effort),
     outcome: $outcome,
     verdict: (if $verdict == "" then null else $verdict end), result: $label,
     review: $review, findings_total: ($heads | length), findings: $heads[0:$max],
     base: (if $kind == "diff" then ($s.base_commit | commit) else null end),
     fallback_next: ((try $s.fallback.next catch null)
       | if type == "number" and . == floor and . > 0 and . < 1000000 then .
         elif type == "string" and test("^[1-9][0-9]{0,5}$") then tonumber
         else null end),
     fallback_why: ((try $s.fallback.why catch null) as $w
       | if $w == "not signed in" or $w == "reviewer error" then $w else "usage limit" end),
     limit_wait: ((try $s.limit_wait catch null)
       | if type == "object" and (.until | type) == "string"
           and (.until | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))
           and (.next | type) == "number" and .next == (.next | floor) and .next > 0 and .next < 1000000
         then {until: .until, next: .next} else null end)}'
}

# The review's JSON record.
summary_record() { # RUNDIR RUN
  local rd="$1" kind n items=""
  for kind in round diff; do
    n=1
    while [ -e "$rd/$kind-$n.status.json" ]; do
      items="$items$(summary_item "$rd" "$kind" "$n")
"
      n=$((n + 1))
    done
  done
  printf '%s' "$items" | jq -s -c --arg run "$2" --arg plan "$(basename "$REAL")" \
    --slurpfile rj "$rd/run.json" "$SUMMARY_JQ_DEFS"'
    . as $items | ($rj[0] // {}) as $r |
    ($r.switches | if type == "array" then map(select(type == "object")) else [] end) as $sw |
    {plan: ($plan | clean), run: $run, base: ($r.base | commit),
     reviewers: ([{name: (if ($sw | length) > 0 then $sw[0].from else $r.reviewer end | name),
                   from: null, reason: null}]
                 + ($sw | map({name: (.to | name),
                   from: (.before | if type == "string" and test("^(round|diff)-[1-9][0-9]{0,5}$")
                          then capture("^(?<k>[a-z]+)-(?<n>[0-9]+)$")
                               | (if .k == "diff" then "audit" else "round" end) + " " + .n
                          else null end),
                   reason: (.reason | if . == "asked" or . == "usage limit" or . == "limit reset" or . == "not signed in"
                            or . == "reviewer error" or . == "unavailable" or . == "first in the order" then . else null end)}))),
     items: $items}'
}

# The Markdown, from a record on stdin.
summary_markdown() {
  jq -r "$SUMMARY_JQ_DEFS"'
    . as $r |
    def step: (if .kind == "audit" then "Audit" else "Round" end) + " \(.n)";
    ($r.reviewers[0].name
     + ([$r.reviewers[1:][] | ", then \(.name)"
         + (if .from then " from \(.from)" else "" end)
         + (if .reason then " (\(.reason))" else "" end)] | join(""))) as $who |
    "#### Review history (rex-pair)\n\n"
    + "Review \($r.run | codespan) of \($r.plan | codespan)"
    + (if $r.base then ", base `\($r.base)`" else "" end)
    + ". Reviewer: \($who).\n\n"
    + (if ($r.items | length) == 0 then "No rounds yet.\n"
       else "| Step | Reviewer | Result | Findings |\n|---|---|---|---|\n"
         + ([$r.items[] |
             "| \(step)"
             + (if .base and .base != $r.base then " (base `\(.base)`)" else "" end)
             + " | \(.reviewer)"
             + (if .model or .effort then " (" + ([(.model // empty | "`\(.)`"), (.effort // empty)] | join(", ")) + ")" else "" end)
             + " | \(.result)"
             + (if .fallback_next then " (\(.fallback_why); rerun as \(if .kind == "audit" then "audit" else "round" end) \(.fallback_next))" else "" end)
             + (if .limit_wait then " (usage limit; waited until \(.limit_wait.until) for \(if .kind == "audit" then "audit" else "round" end) \(.limit_wait.next))" else "" end)
             + " | \(if .review then .findings_total else "–" end) |\n"] | join(""))
       end)
    + ([$r.items[] | select(.findings_total > 0) |
        "\n**\(step)** (\(.result))\n"
        + ([.findings | to_entries[] | "\(.key + 1). \(.value | codespan)\n"] | join(""))
        + (if .findings_total > (.findings | length)
           then "\n…and \(.findings_total - (.findings | length)) more\n" else "" end)] | join(""))'
}

cmd_summary() { # [--run RUN] [--json] -- PLAN
  local run="" json=0 rd
  while [ $# -gt 0 ]; do
    case "$1" in
      --run)
        [ $# -ge 2 ] || die "--run needs a review ID."
        run="$2"
        shift
        ;;
      --json) json=1 ;;
      --)
        shift
        break
        ;;
      *) die "unknown option for summary: $1 (see --help)" ;;
    esac
    shift
  done
  need_basics
  [ -z "$run" ] || valid_run "$run"
  resolve_plan "${1:-}"
  if [ -z "$run" ]; then
    run="$(current_run 2>/dev/null)"
    printf '%s' "$run" | grep -Eq '^[a-z0-9-]{8,64}$' || {
      printf 'rex-pair: no review of this plan yet.\n' >&2
      exit 1
    }
  fi
  rd="$PLANDIR/runs/$run"
  jq -e 'type == "object"' "$rd/run.json" >/dev/null 2>&1 || {
    printf 'rex-pair: no review %s for this plan.\n' "$run" >&2
    exit 1
  }
  if [ "$json" = 1 ]; then
    summary_record "$rd" "$run" | jq .
  else
    summary_record "$rd" "$run" | summary_markdown
  fi
}
