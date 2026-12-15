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

  local rd="$PLANDIR/runs/$run" pre s outcome err t=0 seen_failure="" since next
  local hop="" waiting="" said=""
  pre="$rd/$kind-$n"
  s="$pre.status.json"
  since="$(date +%s)"
  # t counts only while something should be happening: it starts again at each rerun, and
  # stands still while the review pane waits for a limit to reset.
  while :; do
    if [ ! -e "$s" ]; then
      # The pane waits for a reviewer (wait_for_reviewer in order.sh), however long it takes.
      if limit_waiting "$rd" "$kind" "$n"; then
        waiting=1
        if [ "$said" != "$WAITING_UNTIL" ]; then
          said="$WAITING_UNTIL"
          printf 'limit: every reviewer that can run is at its usage limit; %s %s starts by itself at %s, or sooner\n' \
            "$(kind_word "$kind")" "$n" "$(clean_text "$said")"
        fi
        sleep 2
        continue
      fi
      # Nobody will run it: the command that was to rerun it, or that waited, has ended. With
      # neither seen, it is a round that someone is about to start.
      if [ -n "$waiting" ] || [ -n "$hop" ]; then
        if [ -n "$hop" ] && id_alive "$hop"; then
          waiting="" # it is starting the round
        else
          sleep 1
          if [ ! -e "$s" ] && ! limit_waiting "$rd" "$kind" "$n" &&
            ! { [ -L "$PLANDIR/lock" ] && id_alive "$(lock_owner)"; }; then
            if err="$(attempt_failed "$run" "$kind" "$n" "$since")"; then
              printf 'rex-pair: %s-%s did not start: %s\n' "$kind" "$n" "$err"
            else
              printf 'rex-pair: %s-%s did not start: the review pane command that was to run it ended.\n' "$kind" "$n"
            fi
            return 1
          fi
        fi
      fi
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
        # A usage limit (or a missing sign-in): the pane runs it again as the next one, now or
        # when a limit resets. Follow it, for as many reruns as there are.
        next="$(jq -r '.fallback.next // .limit_wait.next // empty' "$s" 2>/dev/null)"
        if [ "$next" = "$((n + 1))" ]; then
          wait_hop_line "$s" "$(kind_word "$kind")" "$n"
          hop="$(round_runner_id "$pre")"
          n="$next" pre="$rd/$kind-$next" s="$rd/$kind-$next.status.json" t=0 seen_failure="" waiting="" said=""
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

# Is the review pane waiting right now for a reviewer for round (or audit) N? Sets
# WAITING_UNTIL, the earliest reset. The record of a pane that is gone doesn't count.
WAITING_UNTIL=""
limit_waiting() { # RUNDIR round|diff N
  local rec
  rec="$(jq -r --arg kind "$2" --argjson n "$3" 'select(.kind == $kind and .n == $n)
    | "\(.runner_id) \(.until)"' "$1/limit-wait.json" 2>/dev/null)"
  [ -n "$rec" ] || return 1
  WAITING_UNTIL="${rec##* }"
  id_alive "${rec% *}"
}

# The line for a rerun: "fallback: round 2 failed on codex (usage limit); round 3 runs on ..."
wait_hop_line() { # STATUS.json KIND-WORD N
  clean_text "$(jq -r --arg kind "$2" --argjson n "$3" '
    "fallback: \($kind) \($n) failed on \(.reviewer // "?") (\(.fallback.why // "usage limit")); \($kind) \($n + 1) "
    + (if .fallback then "runs on \(.fallback.reviewer // "?")" else "waits for a reviewer" end)' "$1" 2>/dev/null)"
  printf '\n'
}

# Print how a finished round ended; exit 0 only for a completed round with a verdict.
wait_report() { # PRE
  local s="$1.status.json" outcome verdict list
  outcome="$(jq -r '.outcome' "$s")"
  verdict="$(jq -r '.verdict // empty' "$s")"
  # Who was passed over for this round, and, when nobody at all can run, why.
  list="$(jq -c '.skipped // []' "$s" 2>/dev/null | skipped_words)"
  [ -z "$list" ] || printf 'skipped: %s\n' "$list"
  list="$(jq -c '.fallback_exhausted // []' "$s" 2>/dev/null | skipped_words)"
  [ -z "$list" ] || printf 'fallback: no reviewer can run: %s\n' "$list"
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
