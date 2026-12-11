# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# `rex-pair wait`: block until one exact round or audit has finished, then say how it ended.
#
# It waits for that number only, never "the latest", so it can't hand back the previous
# round's result; `rex-pair next` says which number the next review command will use. It
# returns early when the round can't happen: the review command failed before starting it
# (see record_attempt_failure), or its runner died mid-round.

ATTEMPT_FILE="" ATTEMPT_RUN="" ATTEMPT_KIND="" ATTEMPT_N=""

# Called by die() while a review command is starting: note why it failed, so a waiter
# for that round can stop waiting and say so. Lock-busy failures are not recorded:
# another runner is working on the plan, and its round may be the one being waited for.
record_attempt_failure() { # MESSAGE
  [ -n "$ATTEMPT_FILE" ] || return 0
  local f="$ATTEMPT_FILE"
  ATTEMPT_FILE=""
  mkdir -p "$(dirname "$f")" 2>/dev/null || return 0
  jq -n --arg run "$ATTEMPT_RUN" --arg kind "$ATTEMPT_KIND" --arg n "$ATTEMPT_N" \
    --arg at "$(now)" --arg epoch "$(date +%s)" --arg pid "$$" --arg error "$1" \
    '{run: $run, kind: $kind, n: ($n | tonumber), at: $at, at_epoch: ($epoch | tonumber),
      pid: ($pid | tonumber), outcome: "failed", error: $error}' 2>/dev/null | publish "$f" 2>/dev/null
}

# The number the next round (or audit) of RUN will get: 1 + every one so far, whatever
# its outcome (failed, timed-out and abandoned rounds count too).
next_number() { # RUN KIND
  local n=1
  while [ -e "$PLANDIR/runs/$1/$2-$n.status.json" ]; do n=$((n + 1)); done
  printf '%s' "$n"
}

# Start recording failures of the review command about to run round/audit N of RUN.
# `--start` is always round 1: if the ID is already used, that's round 1 failing to start.
begin_attempt() { # RUN KIND [N]
  ATTEMPT_RUN="$1" ATTEMPT_KIND="$2" ATTEMPT_N="${3:-$(next_number "$1" "$2")}"
  ATTEMPT_FILE="$PLANDIR/last-attempt.json"
  rm -f "$ATTEMPT_FILE"
}

# How old a recorded failure may be, relative to when `wait` started, and still count:
# the review command is sent just before `wait` runs, so its failure is recent. An older
# one is from an earlier try at the same number.
ATTEMPT_FRESH=120

# A recent failed attempt at exactly this round, with no live lock holder that could still
# run it.
attempt_failed() { # RUN KIND N SINCE-EPOCH -> prints the error
  local f="$PLANDIR/last-attempt.json"
  [ -f "$f" ] || return 1
  jq -e --arg run "$1" --arg kind "$2" --argjson n "$3" --argjson since "$(($4 - ATTEMPT_FRESH))" \
    '.run == $run and .kind == $kind and .n == $n and .outcome == "failed"
     and (.at_epoch // 0) >= $since' "$f" >/dev/null 2>&1 ||
    return 1
  [ -L "$PLANDIR/lock" ] && id_alive "$(lock_owner)" && return 1
  jq -r '.error // "unknown error"' "$f"
}

# How long `wait` waits: 25 minutes by default (a round's own limit is 20).
WAIT_LIMIT="${REX_PAIR_WAIT_TIMEOUT:-1500}"

cmd_wait() { # --run RUN (--round N | --audit N) [--timeout SEC] -- PLAN
  local run="" kind="" n="" limit="$WAIT_LIMIT"
  while [ $# -gt 0 ]; do
    case "$1" in
      --run | --round | --audit | --timeout)
        [ $# -ge 2 ] || die "$1 needs a value."
        case "$1" in
          --run) run="$2" ;;
          --round | --audit)
            [ -z "$kind" ] || die "give --round or --audit, not both."
            kind="round"
            [ "$1" = --audit ] && kind="diff"
            n="$2"
            ;;
          --timeout) limit="$2" ;;
        esac
        shift
        ;;
      --)
        shift
        break
        ;;
      *) die "unknown option for wait: $1 (see --help)" ;;
    esac
    shift
  done
  [ -n "$run" ] || die "wait needs --run RUN."
  [ -n "$kind" ] || die "wait needs --round N or --audit N (the number you just started)."
  case "$n" in '' | 0* | *[!0-9]*) die "--round/--audit needs a number from 1 up: $n" ;; esac
  case "$limit" in '' | *[!0-9]*) die "--timeout must be a number of seconds: $limit" ;; esac
  need_basics
  valid_run "$run"
  resolve_plan "${1:-}"

  local rd="$PLANDIR/runs/$run" pre s outcome err t=0 seen_failure="" since fb="" fb_t=0 fb_n hops=0
  local lhops=0 lw_runner="" lw_until lw_left fb_max
  local fb_limit="${REX_PAIR_TEST_FALLBACK_WAIT:-60}"
  case "$fb_limit" in '' | *[!0-9]*) fb_limit=60 ;; esac
  fb_max="$fb_limit"
  # Waited for afresh while the pane still waits out a limit for this round (the round
  # before it named it, and its runner is alive): follow it just as if this wait had seen
  # that round end. With the runner gone, the round is someone else's (a retry by hand):
  # wait for it as for any other.
  local prev="$rd/$kind-$((n - 1)).status.json"
  if [ "$n" -gt 1 ] && [ ! -e "$rd/$kind-$n.status.json" ] &&
    [ "$(jq -r '.limit_wait.next // empty' "$prev" 2>/dev/null)" = "$n" ] &&
    id_alive "$(round_runner_id "$rd/$kind-$((n - 1))")"; then
    lw_until="$(jq -r '.limit_wait.until_epoch // empty | numbers | floor' "$prev" 2>/dev/null)"
    case "$lw_until" in '' | *[!0-9]*) lw_until="$(date +%s)" ;; esac
    fb="$(jq -r '.limit_wait.reviewer // empty' "$prev" 2>/dev/null)"
    lw_runner="$(round_runner_id "$rd/$kind-$((n - 1))")"
    lhops=1
    lw_left=$((lw_until - $(date +%s)))
    [ "$lw_left" -ge 0 ] || lw_left=0
    fb_max=$((lw_left + fb_limit))
    limit=$((lw_left + limit))
  fi
  pre="$rd/$kind-$n"
  s="$pre.status.json"
  since="$(date +%s)"
  while :; do
    # Following a fallback: only the next round on the fallback reviewer counts. If it
    # doesn't appear soon after, the rerun never started (it lost the lock, say).
    if [ -n "$fb" ] && ! [ "$(jq -r '.reviewer // empty' "$s" 2>/dev/null)" = "$fb" ]; then
      # A limit wait: the pane sleeps until the reset, then runs it. If the pane's command
      # ended first, it never will.
      if [ -n "$lw_runner" ] && [ ! -e "$s" ] && ! id_alive "$lw_runner"; then
        sleep 1
        if [ ! -e "$s" ]; then
          printf 'rex-pair: the limit wait for %s %s stopped (its review pane command ended).\n' "$(kind_word "$kind")" "$n"
          return 1
        fi
      fi
      # Seen twice, a moment apart, as below: a retry that just started would clear it.
      if err="$(attempt_failed "$run" "$kind" "$n" "$since")"; then
        if [ "$seen_failure" = "$err" ]; then
          printf 'rex-pair: %s %s-%s on %s did not start: %s\n' "$(hop_word "$lw_runner")" "$kind" "$n" "$fb" "$err"
          return 1
        fi
        seen_failure="$err"
      else
        seen_failure=""
      fi
      if [ "$fb_t" -ge "$fb_max" ] || [ "$t" -ge "$limit" ]; then
        printf 'rex-pair: %s %s-%s on %s did not start.\n' "$(hop_word "$lw_runner")" "$kind" "$n" "$fb"
        return 1
      fi
      sleep 2
      t=$((t + 2)) fb_t=$((fb_t + 2))
      continue
    fi
    # Checked first: `--start` with an ID that's already used fails as round 1 while an
    # older review's round-1 status exists, and that old result must not be reported.
    if err="$(attempt_failed "$run" "$kind" "$n" "$since")"; then
      # Seen twice, a moment apart: a retry that just started would have cleared it.
      if [ "$seen_failure" = "$err" ]; then
        printf 'rex-pair: %s-%s did not start: %s\n' "$kind" "$n" "$err"
        return 1
      fi
      seen_failure="$err"
    elif [ -f "$s" ]; then
      seen_failure=""
      outcome="$(jq -r '.outcome // empty' "$s" 2>/dev/null)"
      if [ -n "$outcome" ] && [ "$outcome" != running ]; then
        # A usage limit, rerun on the next fallback reviewer in the same review: wait for
        # that, hop after hop (8 at most, the longest list REX_PAIR_FALLBACK allows).
        fb_n="$(jq -r '.fallback.next // empty' "$s" 2>/dev/null)"
        if [ "$hops" -lt 8 ] && [ "$fb_n" = "$((n + 1))" ]; then
          hops=$((hops + 1)) fb_t=0
          fb="$(jq -r '.fallback.reviewer // empty' "$s" 2>/dev/null)"
          printf 'fallback: %s %s failed on %s (usage limit); %s %s runs on %s\n' \
            "$(kind_word "$kind")" "$n" "$(clean_text "$(jq -r '.reviewer // "?"' "$s")")" \
            "$(kind_word "$kind")" "$fb_n" "$(clean_text "$fb")"
          n="$fb_n" pre="$rd/$kind-$fb_n" s="$rd/$kind-$fb_n.status.json" seen_failure=""
          fb_max="$fb_limit" lw_runner=""
          continue
        fi
        # In a lane, every reviewer at its limit: the pane waits for a reset, then runs the
        # next one (3 waits at most, as the pane allows). Follow it, however long the wait.
        fb_n="$(jq -r '.limit_wait.next // empty' "$s" 2>/dev/null)"
        if [ "$lhops" -lt 3 ] && [ "$fb_n" = "$((n + 1))" ]; then
          lw_until="$(jq -r '.limit_wait.until_epoch // empty | numbers | floor' "$s" 2>/dev/null)"
          case "$lw_until" in '' | *[!0-9]*) lw_until="$(date +%s)" ;; esac
          lhops=$((lhops + 1)) fb_t=0
          fb="$(jq -r '.limit_wait.reviewer // empty' "$s" 2>/dev/null)"
          lw_runner="$(round_runner_id "$pre")"
          printf 'limit: every reviewer is at its usage limit; %s %s runs on %s at %s\n' \
            "$(kind_word "$kind")" "$fb_n" "$(clean_text "$fb")" "$(clean_text "$(jq -r '.limit_wait.until // "?"' "$s")")"
          lw_left=$((lw_until - $(date +%s)))
          [ "$lw_left" -ge 0 ] || lw_left=0
          fb_max=$((lw_left + fb_limit))
          limit=$((t + lw_left + WAIT_LIMIT))
          n="$fb_n" pre="$rd/$kind-$fb_n" s="$rd/$kind-$fb_n.status.json" seen_failure=""
          continue
        fi
        wait_report "$pre"
        return
      fi
      # Its runner is gone without finishing: the round won't end by itself.
      if [ "$outcome" = running ] && ! id_alive "$(round_runner_id "$pre")"; then
        sleep 1 # it may have just finished: read once more before reporting
        outcome="$(jq -r '.outcome // empty' "$s" 2>/dev/null)"
        if [ "$outcome" = running ]; then
          printf 'rex-pair: %s-%s stopped: its runner is gone (crashed or killed).\n' "$kind" "$n"
          printf '  status: %s\n  next: %s\n' "$s" "$(cmd_for stop)"
          return 1
        fi
        continue
      fi
    else
      seen_failure=""
    fi
    if [ "$t" -ge "$limit" ]; then
      printf 'rex-pair: gave up after %s s waiting for %s-%s of review %s.\n' "$limit" "$kind" "$n" "$run"
      printf '  expected: %s\n' "$s"
      return 124
    fi
    sleep 2
    t=$((t + 2))
  done
}

# How a hop that never started is named: a rerun after a limit wait, or a fallback.
hop_word() { # LIMIT-WAIT-RUNNER
  if [ -n "$1" ]; then printf 'limit-wait rerun'; else printf fallback; fi
}

# Print how a finished round ended; exit 0 only for a completed round with a verdict.
wait_report() { # PRE
  local s="$1.status.json" outcome verdict gone
  outcome="$(jq -r '.outcome' "$s")"
  verdict="$(jq -r '.verdict // empty' "$s")"
  # The fallback list ran out: every entry was used by this review or can't run. Only
  # checked names and the two known reasons are printed.
  gone="$(jq -r '(.fallback_exhausted // empty) | if type == "array" then
      [.[] | select((.reviewer | type) == "string" and (.reviewer | test("^[a-z0-9-]{1,32}$"))
                    and (.why == "used" or .why == "unavailable"))
           | "\(.reviewer): \(.why)"] | join(", ") else empty end' "$s" 2>/dev/null)"
  [ -n "$gone" ] && printf 'fallback: none left (%s)\n' "$gone"
  local nowait
  nowait="$(jq -r '.limit_wait.none // empty | strings' "$s" 2>/dev/null)"
  [ -n "$nowait" ] && printf 'limit: no wait (%s)\n' "$(clean_text "$nowait")"
  printf 'outcome: %s\n' "$outcome"
  printf 'verdict: %s\n' "${verdict:-none}"
  printf 'reviewer: %s\n' "$(clean_text "$(jq -r '.reviewer // "unknown"' "$s")")"
  printf 'status: %s\n' "$s"
  [ -f "$1.review.md" ] && printf 'review: %s\n' "$1.review.md"
  if [ "$outcome" != ok ]; then
    jq -r '"error: " + (.error // .stderr_tail // "" | tostring)' "$s"
    return 1
  fi
}

# `rex-pair next`: the round or audit number the next review command for RUN will use,
# so Claude can wait for exactly that one.
cmd_next() { # --run RUN (--round | --audit) -- PLAN
  local run="" kind=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --run)
        [ $# -ge 2 ] || die "--run needs a review ID."
        run="$2"
        shift
        ;;
      --round) kind="round" ;;
      --audit) kind="diff" ;;
      --)
        shift
        break
        ;;
      *) die "unknown option for next: $1 (see --help)" ;;
    esac
    shift
  done
  [ -n "$run" ] || die "next needs --run RUN."
  [ -n "$kind" ] || die "next needs --round or --audit."
  need_basics
  valid_run "$run"
  resolve_plan "${1:-}"
  next_number "$run" "$kind"
  printf '\n'
}
