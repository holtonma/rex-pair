# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# One review round (kind "round") or implementation audit (kind "diff").
#
# The reviewer is started through a tiny launcher that is its own process group: it
# records its group ID, then waits for a "go" file before exec'ing the reviewer, and gives
# up if this runner dies first. So a reviewer never runs without its group ID on disk, and
# `stop`, the timeout and crash recovery can always end the whole group.

RD="" PRE="" N="" KIND="" STATUS_FINAL="" PGID="" PGID_START="" VIEW_PID="" WATCH_PID=""
PICKED_OVER="[]"
STARTED="" HEAD="" DIRTY="" PLAN_SHA="" REPO="" BASE="" BASE_COMMIT="" REVIEWER_ERROR=""
SCRATCH="" SCRATCH_LEFT="" START_EPOCH="" FALLBACK_TO="" FALLBACK_EXHAUSTED=""
LIMIT_SEEN="" LIMIT_RESET="" LIMIT_WAIT=""

git_head() { git -C "$1" rev-parse HEAD 2>/dev/null || printf 'none'; }
git_dirty() {
  if git -C "$1" rev-parse --git-dir >/dev/null 2>&1; then
    [ -n "$(git -C "$1" status --porcelain 2>/dev/null | head -n 1)" ] && printf true || printf false
  else
    printf null
  fi
}

write_status() { # outcome verdict exit_code
  local review_sha=null
  [ -f "$PRE.review.md" ] && review_sha="\"$(sha_file "$PRE.review.md")\""
  jq -n \
    --argjson round "$N" --arg kind "$KIND" --arg outcome "$1" --arg verdict "$2" --arg code "$3" \
    --arg runner "$$" --arg runner_id "$(my_id)" --arg pgid "$PGID" --arg pgid_start "$PGID_START" \
    --arg started "$STARTED" --arg finished "$(now)" \
    --arg repo "$REPO" --arg head "$HEAD" --argjson dirty "$DIRTY" \
    --arg base "$BASE" --arg base_commit "$BASE_COMMIT" \
    --arg plan_sha "$PLAN_SHA" --argjson review_sha "$review_sha" \
    --arg reviewer "$REVIEWER_NAME" \
    --arg session "$(jq -r '.session // ""' "$RD/run.json")" \
    --arg stderr "$(tail -c 600 "$PRE.stderr.txt" 2>/dev/null)" \
    --arg error "$REVIEWER_ERROR" --arg scratch_left "$SCRATCH_LEFT" \
    --arg model "${REVIEWER_MODEL:-}" --arg effort "${REVIEWER_EFFORT:-}" \
    --arg fallback "$FALLBACK_TO" --argjson next "$((N + 1))" \
    --argjson exhausted "${FALLBACK_EXHAUSTED:-null}" \
    --arg limit_seen "$LIMIT_SEEN" --arg limit_reset "$LIMIT_RESET" \
    --argjson limit_wait "${LIMIT_WAIT:-null}" --argjson skipped "$PICKED_OVER" --arg rerun "$RERUN_WHY" \
    '{round: $round, kind: $kind, outcome: $outcome,
      verdict: (if $verdict == "" then null else $verdict end),
      exit_code: (if $code == "" then null else ($code | tonumber) end),
      runner_pid: ($runner | tonumber), runner_id: $runner_id,
      pgid: (if $pgid == "" then null else ($pgid | tonumber) end),
      pgid_start: (if $pgid_start == "" then null else $pgid_start end),
      started_at: $started, finished_at: (if $outcome == "running" then null else $finished end),
      repo: $repo, head: $head, dirty: $dirty,
      base: (if $base == "" then null else $base end),
      base_commit: (if $base_commit == "" then null else $base_commit end),
      plan_sha: $plan_sha, review_sha: $review_sha, reviewer: $reviewer,
      model: (if $model == "" then null else $model end),
      effort: (if $effort == "" then null else $effort end),
      session: (if $session == "" then null else $session end),
      error: (if $error == "" then null else $error end), stderr_tail: $stderr}
     + (if $scratch_left == "" then {} else {scratch_left: $scratch_left} end)
     + (if $fallback == "" then {} else {fallback: {reviewer: $fallback, next: $next, why: $rerun}} end)
     + (if $skipped == [] then {} else {skipped: $skipped} end)
     + (if $exhausted == null then {} else {fallback_exhausted: $exhausted} end)
     + (if $limit_seen == "" then {} else {limit: {reviewer: $reviewer,
          reset_epoch: (if $limit_reset == "" then null else ($limit_reset | tonumber) end)}} end)
     + (if $limit_wait == null then {} else {limit_wait: $limit_wait} end)' |
    publish "$PRE.status.json"
}

on_exit() {
  local early=""
  end_helper "$WATCH_PID"
  end_helper "$VIEW_PID"
  if [ -n "$PRE" ] && [ -z "$STATUS_FINAL" ]; then
    stop_group "$PGID" "$PGID_START"
    scratch_cleanup
    rm -f "$PRE.review.md.tmp"
    write_status failed "" "" 2>/dev/null
    early=1
  fi
  drop_lock
  # Display only, after the cleanup and in a subshell: it can never skip either.
  if [ -n "$early" ]; then
    (
      err="$REVIEWER_ERROR"
      [ -n "$err" ] || err="$(awk 'NF { l = $0 } END { print l }' "$PRE.stderr.txt" 2>/dev/null)"
      [ -n "$err" ] || err="stopped before the review finished"
      print_banner failed "" "$KIND" "$N" "$(($(date +%s) - ${START_EPOCH:-0}))" "$err" "$PRE.review.md" "${REVIEWER_NAME:-}" 2>/dev/null
      program_status error
      # Its own warnings (a bad REX_PAIR_NOTIFY, no notifier) still reach the pane.
      notify_round failed "" "$KIND" "$N" "${REAL##*/}" "$PRE.review.md"
    ) || true
  fi
}
on_signal() { exit 130; }

# Remove this round's scratch folder; if it can't be, keep its record (for `stop`) and
# say so in the final status.
scratch_cleanup() {
  [ -n "$SCRATCH" ] || return 0
  scratch_rm "$PRE" || SCRATCH_LEFT="$SCRATCH"
}

# A scratch folder for adapters that want one: under TMPDIR, never in the plans folder,
# recorded (real path and real parent) before the reviewer can start.
make_scratch() {
  local parent
  parent="$(cd -P "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P)" || die "cannot use the temp folder ${TMPDIR:-/tmp}."
  SCRATCH="$(mktemp -d "$parent/rex-pair-scratch.XXXXXX")" || die "cannot create a scratch folder in $parent."
  SCRATCH="$(cd -P "$SCRATCH" && pwd -P)" || die "cannot read the scratch folder $SCRATCH."
  # No reviewer starts with a folder nobody can find again: no record, no round.
  if ! jq -n --arg d "$SCRATCH" --arg p "$parent" '{dir: $d, parent: $p}' | publish "$PRE.scratch" ||
    [ ! -f "$PRE.scratch" ]; then
    local made="$SCRATCH"
    SCRATCH=""
    scratch_ok "$made" "$parent" && rmdir "$made" 2>/dev/null
    [ -e "$made" ] && die "cannot record the scratch folder in $PRE.scratch; remove it yourself: $made"
    die "cannot record the scratch folder in $PRE.scratch."
  fi
}

# The last non-empty line, without CR or trailing blanks, decides the verdict.
parse_verdict() {
  case "$(awk 'NF { l = $0 } END { print l }' "$1" | tr -d '\r' | sed 's/[[:space:]]*$//')" in
    "VERDICT: SHIP") printf SHIP ;;
    "VERDICT: HOLD") printf HOLD ;;
  esac
}

# Whether text from a failed round says the reviewer hit a usage or rate limit. The same
# terms as the greenlight rule.
usage_limited() { # TEXT
  printf '%s\n' "$1" | LC_ALL=C grep -Eiq 'usage limit|rate limit|quota|try again at|(^|[^0-9])429([^0-9]|$)'
}

# The moment a usage-limit message says the limit resets, as an epoch, or nothing when no
# reset time can be read. NOW is the current epoch. Times without a zone are local time.
# Recognized: "...|1765432100" (an epoch after a bar); "try again in 2 hours 13 minutes",
# "retry in 41.5s", "resets in 5m"; "try again at 3:05 PM", "resets 3pm", "reset at 15:05";
# "Dec 11th, 2026 3:05 PM" (no year: this year, or next year if that is over a day past).
limit_reset_epoch() { # TEXT NOW
  local off
  off="$(date +%z)" # +HHMM or -HHMM, now
  case "$off" in [+-][0-9][0-9][0-9][0-9]) ;; *) off=+0000 ;; esac
  printf '%s' "$1" | jq -R -s -r --argjson now "$2" --arg off "$off" '
    def dfc($y; $m; $d):
      (if $m <= 2 then $y - 1 else $y end) as $y2 |
      (($y2 / 400) | floor) as $era | ($y2 - $era * 400) as $yoe |
      ((($m + 9) % 12)) as $mp |
      (((153 * $mp + 2) / 5) | floor) + $d - 1 | . as $doy |
      ($yoe * 365 + (($yoe / 4) | floor) - (($yoe / 100) | floor) + $doy) as $doe |
      $era * 146097 + $doe - 719468;
    def hour24($h; $ap):
      if $ap == null or $ap == "" then (if $h <= 23 then $h else null end)
      elif $h < 1 or $h > 12 then null
      elif ($ap | ascii_downcase) == "am" then (if $h == 12 then 0 else $h end)
      else (if $h == 12 then 12 else $h + 12 end) end;
    ((($off[1:3] | tonumber) * 3600 + ($off[3:5] | tonumber) * 60)
      * (if $off[0:1] == "-" then -1 else 1 end)) as $tz |
    ($now + $tz) as $local |
    ($now - ($local % 86400)) as $midnight |
    (($local / 86400) | floor) as $today |
    ($local | todate | .[0:4] | tonumber) as $year |
    . as $t |
    def months: ["jan","feb","mar","apr","may","jun","jul","aug","sep","oct","nov","dec"];
    [
      ($t | capture("\\|\\s*(?<e>[0-9]{10})(?![0-9])") | .e | tonumber),
      ($t | capture("(?i)\\b(?<mon>jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\.?\\s+(?<d>[0-9]{1,2})(st|nd|rd|th)?,?(\\s+(?<y>[0-9]{4}))?,?\\s+(at\\s+)?(?<h>[0-9]{1,2}):(?<m>[0-9]{2})\\s*(?<ap>[ap]m)?\\b")
        | (.mon | ascii_downcase) as $mn | (months | index($mn) + 1) as $mo |
          (.d | tonumber) as $d | (.m | tonumber) as $mi |
          hour24(.h | tonumber; .ap) as $h |
          select($h != null and $mi < 60 and $d >= 1 and $d <= 31) |
          (.y) as $y |
          def at($yy): $midnight + (dfc($yy; $mo; $d) - $today) * 86400 + $h * 3600 + $mi * 60;
          if $y != null then at($y | tonumber)
          elif at($year) < $now - 86400 then at($year + 1)
          else at($year) end),
      ($t | capture("(?i)\\b(try again|retry|resets?)(\\s+after)?\\s+in\\s+(?<p>([0-9]+(\\.[0-9]+)?\\s*[a-z]+[\\s,]*(and\\s+)?)+)")
        | [.p | scan("(?i)([0-9]+)(?:\\.[0-9]+)?\\s*(days?|d|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)(?![a-z])")
           | (.[0] | tonumber) * (.[1] | ascii_downcase
               | if test("^d") then 86400 elif test("^h") then 3600 elif test("^m") then 60 else 1 end)]
        | select(length > 0) | $now + add),
      ($t | capture("(?i)\\b(try again at|resets? at|resets)\\s+(?<h>[0-9]{1,2})(:(?<m>[0-9]{2}))?\\s*(?<ap>[ap]m)?\\b")
        | select(.m != null or .ap != null) |
          hour24(.h | tonumber; .ap) as $h | ((.m // "0") | tonumber) as $mi |
          select($h != null and $mi < 60) |
          ($midnight + $h * 3600 + $mi * 60) | if . <= $now - 600 then . + 86400 else . end)
    ] | first // empty' 2>/dev/null
}

# Whether text from a failed round says the reviewer isn't signed in.
signed_out() { # TEXT
  printf '%s\n' "$1" | LC_ALL=C grep -Eiq "$SIGNED_OUT_RE"
}
SIGNED_OUT_RE="authentication required|paste the authorization code|not (logged|signed) in|run /login|run '?(codex|agy|claude auth) login|401 unauthorized|oauth token (has )?(expired|been revoked)|invalid api key|refresh token (was|has|could)"

# Whether the reviewer is asking for a sign-in instead of reviewing: it printed that as plain
# text, and no event (a JSON line) yet. A review that only talks about signing in has events.
asks_sign_in() { # PRE
  ! LC_ALL=C grep -q '^{' "$1.events.jsonl" 2>/dev/null &&
    cat "$1.stderr.txt" "$1.events.jsonl" 2>/dev/null | LC_ALL=C grep -Eiq "$SIGNED_OUT_RE"
}

# After a round: whether to rerun it, and who runs it (pick_reviewer, order.sh). A usage
# limit, a missing sign-in, or the reviewer failing by itself (it crashed, timed out, or left
# no review at all) does that; a review without a verdict is left to the usual retry. Each is
# recorded first, for every session, so the next pick skips that reviewer; with no record
# there is no rerun, so this can't go round in circles. Sets RERUN_WHY, FALLBACK_NOTE (a
# banner line) and one of:
#   FALLBACK_TO         who runs the next round now
#   LIMIT_WAIT          (JSON) everyone is at a limit: the next round waits for the first reset
#   FALLBACK_EXHAUSTED  (JSON) nobody can run, for other reasons than a limit
RERUN_WHY="" FALLBACK_NOTE=""
rerun_decide() { # OUTCOME VERDICT EXIT-CODE
  FALLBACK_TO="" FALLBACK_NOTE="" FALLBACK_EXHAUSTED="" LIMIT_SEEN="" LIMIT_RESET="" LIMIT_WAIT="" RERUN_WHY=""
  local text why skipped detail=""
  case "$1" in
    ok)
      limit_clear "$REVIEWER_NAME" "$START_EPOCH"
      return 0
      ;;
    failed) text="$REVIEWER_ERROR
$(tail -c 600 "$PRE.stderr.txt" 2>/dev/null)" ;;
    invalid | timeout) text="$REVIEWER_ERROR" ;;
    *) return 0 ;;
  esac
  if usage_limited "$text"; then
    why=limit RERUN_WHY="usage limit" LIMIT_SEEN=1
    LIMIT_RESET="$(limit_reset_epoch "$text" "$(date +%s)")"
  elif [ -e "$PRE.signin" ] || signed_out "$text"; then
    why=sign-in RERUN_WHY="not signed in"
  elif [ -z "${2:-}" ] && { [ "$1" != invalid ] || [ ! -s "$PRE.review.md" ]; }; then
    why=error RERUN_WHY="reviewer error"
    case "$1" in
      timeout) detail="timed out after $(fmt_secs "$(($(date +%s) - START_EPOCH))")" ;;
      invalid) detail="no review" ;;
      *) detail="exit code ${3:-?}" ;;
    esac
    text="$(printf '%s\n' "$REVIEWER_ERROR" | awk 'NF { print; exit }')"
    [ -n "$text" ] || text="$(awk 'NF { l = $0 } END { print l }' "$PRE.stderr.txt" 2>/dev/null)"
    [ -z "$text" ] || detail="$detail: $(clean_text "$text" | cut -c 1-200)"
  else
    return 0
  fi
  if ! limit_record "$REVIEWER_NAME" "$why" "$LIMIT_RESET" "$detail"; then
    FALLBACK_NOTE="$RERUN_WHY on $REVIEWER_NAME, but $(limits_dir) can't be written; not rerunning"
    return 0
  fi
  pick_reviewer
  skipped="$(skipped_words <<<"$PICK_SKIPPED")"
  if [ -n "$PICK" ]; then
    FALLBACK_TO="$PICK"
    FALLBACK_NOTE="$RERUN_WHY on $REVIEWER_NAME: rerunning as $(kind_word "$KIND") $((N + 1)) on $PICK"
  elif [ -n "$PICK_UNTIL" ]; then
    LIMIT_WAIT="$(jq -c --argjson u "$PICK_UNTIL" --argjson next "$((N + 1))" \
      '{until_epoch: $u, until: ($u | todate), next: $next,
        reviewer: ([.[] | select(.why == "limit" and .until == $u)][0].reviewer)}' <<<"$PICK_SKIPPED")"
    FALLBACK_NOTE="$RERUN_WHY on $REVIEWER_NAME; nobody else can run now, so $(kind_word "$KIND") $((N + 1)) waits"
  elif [ "$why" = error ]; then
    # Nobody else: an ordinary failed round, which a retry by hand may run again here.
    FALLBACK_NOTE="$RERUN_WHY on $REVIEWER_NAME; no other reviewer can run now: $skipped"
  else
    FALLBACK_EXHAUSTED="$PICK_SKIPPED"
    FALLBACK_NOTE="$RERUN_WHY on $REVIEWER_NAME; no reviewer can run: $skipped"
  fi
}

# Move run RD to reviewer NAME before the round named BEFORE (round-N or diff-N): a fresh
# session (sessions belong to one CLI), and the switch kept in run.json's history.
switch_reviewer() { # RD NAME REASON BEFORE
  local from
  if [ "$4" = round-1 ]; then # nobody has reviewed yet: not a switch
    jq --arg to "$2" '.reviewer = $to' "$1/run.json" | publish "$1/run.json"
    return 0
  fi
  from="$(jq -r '.reviewer // "codex"' "$1/run.json")"
  jq --arg to "$2" --arg from "$from" --arg reason "$3" --arg before "$4" --arg at "$(now)" \
    '.reviewer = $to | .session = null
     | .switches = ((.switches // []) + [{from: $from, to: $to, at: $at, before: $before, reason: $reason}])' \
    "$1/run.json" | publish "$1/run.json"
}

build_prompt() { # writes $PRE.prompt.txt
  local k=1 rubric switched
  switched="$(jq -r '(.switches // []) | length' "$RD/run.json" 2>/dev/null)"
  case "$switched" in '' | *[!0-9]*) switched=0 ;; esac
  if [ "$KIND" = diff ]; then
    {
      cat "$SHARE_DIR/rubric-diff.md"
      printf '\n---\n'
      printf -- '- The approved plan (frozen copy): %s\n' "$PRE.plan.md"
      printf -- '- The changes: %s\n' "$PRE.patch"
      printf '  (git diff from base %s (%s) to the working tree, committed and uncommitted,\n' "$BASE" "$BASE_COMMIT"
      printf '  plus a list of new untracked files to read in the repo)\n'
      printf -- '- Repository: %s (HEAD %s)\n' "$REPO" "$HEAD"
      if [ "$N" -gt 1 ]; then
        if [ "$switched" -gt 0 ]; then
          printf 'Earlier audits, some by another reviewer (read them):\n'
        else
          printf 'Your earlier audits:\n'
        fi
        while [ "$k" -lt "$N" ]; do
          [ -f "$RD/diff-$k.review.md" ] && printf '  %s\n' "$RD/diff-$k.review.md"
          k=$((k + 1))
        done
      fi
      # A reviewer new to this review has none of the plan rounds' context.
      if [ "$switched" -gt 0 ]; then
        k=1
        printf "The plan's review rounds:\n"
        while [ -f "$RD/round-$k.status.json" ]; do
          [ -f "$RD/round-$k.review.md" ] && printf '  %s\n' "$RD/round-$k.review.md"
          k=$((k + 1))
        done
      fi
      printf '\nYour tools: %s\n' "$(reviewer_prompt_note)"
    } >"$PRE.prompt.txt"
    return 0
  fi
  rubric="${REX_PAIR_RUBRIC:-$SHARE_DIR/rubric-plan.md}"
  [ -f "$rubric" ] || die "no review rubric at $rubric"
  {
    cat "$rubric"
    printf '\n\n---\nRound %s. The plan to review is this frozen copy (read it, do not edit anything): %s\n' "$N" "$PRE.plan.md"
    printf 'Repository: %s (HEAD %s)\n' "$REPO" "$HEAD"
    if [ "$N" -gt 1 ]; then
      if [ "$switched" -gt 0 ]; then
        printf 'Earlier reviews in this review, some by another reviewer (read them):\n'
      else
        printf 'Your earlier reviews in this session:\n'
      fi
      while [ "$k" -lt "$N" ]; do
        [ -f "$RD/round-$k.review.md" ] && printf '  %s\n' "$RD/round-$k.review.md"
        k=$((k + 1))
      done
    fi
    printf '\nYour tools: %s\n' "$(reviewer_prompt_note)"
  } >"$PRE.prompt.txt"
}

# The changes to audit: everything from the base commit to the working tree.
write_patch() {
  {
    git -C "$REPO" diff "$BASE_COMMIT" 2>/dev/null
    git -C "$REPO" ls-files --others --exclude-standard 2>/dev/null |
      sed 's/^/new file (untracked, read it in the repo): /'
  } >"$PRE.patch"
}

run_round() { # RUN [round|diff] [BASE-REF]
  KIND="${2:-round}"
  RD="$PLANDIR/runs/$1"
  PICKED_OVER="$PICK_SKIPPED" # this round's; rerun_decide picks again for the next one
  REPO="$(jq -r '.repo' "$RD/run.json")"
  [ -d "$REPO" ] || die "the review's repo is gone: $REPO"
  if [ "$KIND" = diff ]; then
    BASE="${3:-$(jq -r '.base // empty' "$RD/run.json")}"
    [ -n "$BASE" ] || die "no base commit to audit from; pass --base REF."
    BASE_COMMIT="$(git -C "$REPO" rev-parse --verify --quiet "$BASE^{commit}")" ||
      die "--base $BASE is not a commit in $REPO."
  fi
  local n=1
  while [ -e "$RD/$KIND-$n.status.json" ]; do n=$((n + 1)); done
  N="$n"
  PRE="$RD/$KIND-$N"
  STARTED="$(now)"
  START_EPOCH="$(date +%s)"
  HEAD="$(git_head "$REPO")"
  DIRTY="$(git_dirty "$REPO")"
  cp "$REAL" "$PRE.plan.md" || die "cannot copy the plan."
  PLAN_SHA="$(sha_file "$PRE.plan.md")"
  style_init
  trap on_exit EXIT
  trap on_signal INT TERM HUP
  write_status running "" ""
  print_header "$KIND" "$N" "$1" "$REVIEWER_NAME" "${REAL##*/}" "$BASE_COMMIT"
  program_status working
  # The round exists now: from here a failure shows in its status, not as a failed start.
  # shellcheck disable=SC2034 # read by die (wait.sh)
  ATTEMPT_FILE=""

  [ "${REVIEWER_SCRATCH:-}" = yes ] && make_scratch
  test_pause scratch-made
  [ "$KIND" = diff ] && write_patch
  build_prompt

  local session out="$PRE.review.md.tmp"
  session="$(jq -r '.session // empty' "$RD/run.json")"
  if [ -z "$session" ]; then
    reviewer_argv_new "$out" "$REPO" "$RD"
  else
    reviewer_argv_resume "$session" "$out" "$REPO" "$RD"
  fi
  : >"$PRE.events.jsonl"

  # The reviewer never sees the variables that switch the gate on, so a Claude reviewer
  # can't trip the gate or follow the review rule itself, nor Rex's, which say where
  # Claude's pane is. (macOS env: every -u before the first NAME=value.)
  local cwd="$REPO" envset=()
  if [ -n "$SCRATCH" ]; then
    cwd="$SCRATCH"
    envset=("TMPDIR=$SCRATCH")
  fi
  set -m
  (cd "$cwd" && exec sh -c '
      l=$1; g=$2; parent=$3; shift 3
      printf "%s\n" "$$" > "$l.tmp" && mv -f "$l.tmp" "$l"
      while [ ! -e "$g" ]; do kill -0 "$parent" 2>/dev/null || exit 70; sleep 0.2; done
      exec "$@"' launcher "$PRE.launched" "$PRE.go" "$$" \
    env -u REX_PAIR -u CODEX_REVIEW -u REX_SERVER -u REX_BLOCK -u REX_SESSION \
    -u REX_PAIR_SESSION -u REX_PAIR_PANE ${envset[@]+"${envset[@]}"} "${REVIEWER_ARGV[@]}") \
    <"$PRE.prompt.txt" >"$PRE.events.jsonl" 2>"$PRE.stderr.txt" &
  local child=$!
  set +m

  local i=0
  while [ ! -f "$PRE.launched" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -f "$PRE.launched" ] || {
    kill -KILL "$child" 2>/dev/null
    die "the reviewer's launcher did not start."
  }
  PGID="$(head -n 1 "$PRE.launched")"
  PGID_START="$(proc_start "$PGID")" # the launcher execs the reviewer: same pid, same start
  write_status running "" ""
  : >"$PRE.go"

  # A readable view of what the reviewer is doing, reading the events file on its own.
  # Both helpers also end themselves if this runner dies without cleaning up (kill -9).
  local me=$$ filter
  filter="$(view_program "$(reviewer_view_filter)")"
  set -m
  (
    (
      while kill -0 "$me" 2>/dev/null; do sleep 1; done
      kill -TERM 0
    ) </dev/null >/dev/null 2>&1 &
    # Raw lines, so a non-JSON line on the reviewer's stdout doesn't end the view.
    tail -n +1 -f "$PRE.events.jsonl" 2>/dev/null |
      jq -R -r --unbuffered "fromjson? | select(type == \"object\") | ($filter)" 2>/dev/null
  ) &
  VIEW_PID=$!

  # Time limit: end the whole group, then mark it. A reviewer that asks for a sign-in gets no
  # answer here, so it is ended at once.
  (
    t=0
    while [ "$t" -lt "$TIMEOUT" ]; do
      kill -0 "$me" 2>/dev/null || exit 0
      if asks_sign_in "$PRE"; then
        : >"$PRE.signin"
        kill -TERM -- "-$PGID" 2>/dev/null
        kill -CONT -- "-$PGID" 2>/dev/null # one stopped at a terminal prompt gets the TERM too
        sleep 2
        kill -KILL -- "-$PGID" 2>/dev/null
        exit 0
      fi
      sleep 1
      t=$((t + 1))
    done
    : >"$PRE.timedout"
    kill -TERM -- "-$PGID" 2>/dev/null
    sleep 10
    kill -KILL -- "-$PGID" 2>/dev/null
  ) </dev/null >/dev/null 2>&1 &
  WATCH_PID=$!
  set +m

  wait "$child"
  local code=$?
  end_helper "$WATCH_PID"
  WATCH_PID=""
  sleep 0.3
  end_helper "$VIEW_PID"
  VIEW_PID=""
  stop_group "$PGID" "$PGID_START" # anything the reviewer left behind
  scratch_cleanup                  # before the final status: a crash here leaves it running

  # Keep the reviewer session for the next rounds. Taken from every round, not just the
  # first, in case a CLI ever continues a resumed session under a new ID.
  local new_session
  new_session="$(reviewer_session_id "$PRE.events.jsonl")"
  if [ -n "$new_session" ] && [ "$new_session" != "$session" ]; then
    jq --arg s "$new_session" '.session = $s' "$RD/run.json" | publish "$RD/run.json"
  fi
  REVIEWER_ERROR="$(reviewer_error "$PRE.events.jsonl" | tr -d '\r' | cut -c 1-600)"

  [ ! -e "$PRE.signin" ] || REVIEWER_ERROR="$REVIEWER_NAME is $(sign_in_words "$REVIEWER_NAME")"

  # Publish the review, then the status.
  [ -s "$out" ] || reviewer_final_message "$PRE.events.jsonl" "$out"
  local verdict="" outcome
  if [ -s "$out" ]; then
    mv -f "$out" "$PRE.review.md"
    verdict="$(parse_verdict "$PRE.review.md")"
  fi
  rm -f "$out"
  if [ -e "$PRE.signin" ]; then
    outcome=failed
  elif [ -e "$PRE.timedout" ]; then
    outcome=timeout
  elif [ "$code" -ne 0 ]; then
    outcome=failed
  elif [ -z "$verdict" ]; then
    outcome=invalid
  else
    outcome=ok
  fi
  # Decided before the final status, so a waiter never sees the failure without its rerun.
  rerun_decide "$outcome" "$verdict" "$code"
  write_status "$outcome" "$verdict" "$code"
  STATUS_FINAL=1
  drop_lock
  local err="$REVIEWER_ERROR"
  [ -n "$err" ] || err="$(awk 'NF { l = $0 } END { print l }' "$PRE.stderr.txt" 2>/dev/null)"
  print_banner "$outcome" "$verdict" "$KIND" "$N" "$(($(date +%s) - START_EPOCH))" "$err" "$PRE.review.md" "$REVIEWER_NAME"
  [ -n "$FALLBACK_NOTE" ] && printf '    fallback %s\n' "$FALLBACK_NOTE"
  if [ "$outcome" = ok ]; then program_status "done"; else program_status error; fi
  notify_round "$outcome" "$verdict" "$KIND" "$N" "${REAL##*/}" "$PRE.review.md" || true
  [ "$outcome" = ok ]
}
