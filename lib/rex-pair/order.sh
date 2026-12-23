# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (LIB_DIR, PLANDIR, ...).
# Which reviewer runs a round: one ordered list, and the first one on it that can run now.
#
# The order (reviewer_order) comes from the environment, the user's config file or the
# built-in default. What is known about each reviewer (reviewer_state) comes from its own
# check and from the limit records. pick_reviewer walks the order with both; it is the only
# place that chooses, at the start of every round and after a limit, and it doesn't look at
# what the review used before.
#
# Limit records: one small JSON file per reviewer, shared by all of the user's sessions:
# {why: "limit" | "sign-in" | "error", until: EPOCH, seen: EPOCH, detail: TEXT}. "error" is
# a round the reviewer itself failed (crashed, timed out, no review): skipped for an hour. Each is replaced whole (publish),
# so sessions writing at once need no lock and can't lose each other's reviewers. A record
# that can't be read counts as none, and the next limit rewrites it.

BUILTIN_ORDER=agy,codex,agy-claude,claude
LIMIT_RETRY=3600        # no reset time given, or a sign-in is needed: try again after this
LIMIT_MAX_RESET=2678400 # a reset over 31 days away was misread: treat it as not given
LIMIT_RECHECK=600       # while waiting, look at every reviewer again this often

order_config() { printf '%s' "$HOME/.config/rex-pair/config.json"; }
limits_dir() { printf '%s' "$HOME/.local/state/rex-pair/limits"; }

# ---- The order ------------------------------------------------------------------------------

ORDER="" ORDER_SRC=""

# Set ORDER from LIST: names separated by commas, repeats dropped (the first counts). SOURCE
# says where it came from, for messages.
order_set() { # LIST SOURCE
  local r out="" list="$1"
  case ",$list," in
    *,none,*) die "$2 can't mix none with reviewers: $(clean_text "$list"). Use none alone." ;;
  esac
  printf '%s' "$list" | LC_ALL=C grep -Eqx '[a-z0-9-]{1,32}(,[a-z0-9-]{1,32}){0,15}' ||
    die "$2 must be reviewers separated by commas (like codex,claude): $(clean_text "$list")"
  for r in ${list//,/ }; do
    case ",$out," in *",$r,"*) ;; *) out="$out${out:+,}$r" ;; esac
  done
  ORDER="$out" ORDER_SRC="$2"
}

# Set ORDER for this environment: REX_PAIR_REVIEWERS; or the older REX_PAIR_REVIEWER, then
# REX_PAIR_FALLBACK (none: no others; unset: the rest of the default); or the default.
reviewer_order() {
  local first rest
  if [ -n "${REX_PAIR_REVIEWERS:-}" ]; then
    order_set "$REX_PAIR_REVIEWERS" REX_PAIR_REVIEWERS
    return 0
  fi
  if [ -z "${REX_PAIR_REVIEWER:-}${REX_PAIR_FALLBACK:-}" ]; then
    order_default
    return 0
  fi
  first="${REX_PAIR_REVIEWER:-codex}" rest="${REX_PAIR_FALLBACK:-}"
  order_set "$first" REX_PAIR_REVIEWER
  order_then "$rest" REX_PAIR_FALLBACK
}

# The user's own default order (config file), or the built-in one.
order_default() {
  local f list
  f="$(order_config)"
  if [ -f "$f" ]; then
    list="$(jq -r 'if type != "object" then "?" elif .reviewers == null then ""
      elif (.reviewers | type) == "array" and (.reviewers | length) > 0 and all(.reviewers[]; type == "string")
      then .reviewers | join(",") else "?" end' "$f" 2>/dev/null)" || list="?"
    [ "$list" != "?" ] || die "$f must be JSON like {\"reviewers\": [\"codex\", \"claude\"]}."
    if [ -n "$list" ]; then
      order_set "$list" "$f"
      return 0
    fi
  fi
  order_set "$BUILTIN_ORDER" "the built-in default"
}

# Put LIST after ORDER's first reviewer. Empty: the default order. none: nothing.
order_then() { # LIST SOURCE
  local first="${ORDER%%,*}" src="$ORDER_SRC"
  if [ "$1" = none ]; then
    order_set "$first" "$src"
    return 0
  fi
  if [ -n "$1" ]; then order_set "$1" "$2"; else order_default; fi
  order_set "$first,$ORDER" "$src, then $ORDER_SRC"
}

# "codex, then claude" for an order.
order_words() { printf '%s' "$1" | sed 's/,/, then /g'; }

# ---- Limit records --------------------------------------------------------------------------

# Reviewer NAME's record while it still holds: sets LIMIT_WHY (limit | sign-in | error),
# LIMIT_UNTIL and LIMIT_DETAIL, or returns 1. One with a time that makes no sense counts as
# none.
LIMIT_WHY="" LIMIT_UNTIL="" LIMIT_DETAIL=""
limit_active() { # NAME
  local rec t
  LIMIT_WHY="" LIMIT_UNTIL="" LIMIT_DETAIL=""
  t="$(date +%s)"
  rec="$(jq -r --argjson now "$t" --argjson max "$((LIMIT_MAX_RESET + 60))" '
    select(type == "object" and (.until | type) == "number" and .until > $now and .until <= $now + $max
           and (.why == "limit" or .why == "sign-in" or .why == "error"))
    | "\(.why) \(.until | floor) \(.detail // "" | tostring | .[0:300])"' \
    "$(limits_dir)/$1.json" 2>/dev/null | head -n 1)"
  [ -n "$rec" ] || return 1
  LIMIT_WHY="${rec%% *}" rec="${rec#* }"
  LIMIT_UNTIL="${rec%% *}" LIMIT_DETAIL="$(clean_text "${rec#* }")"
}

# Record that NAME can't run until RESET plus a minute (the times CLIs print are rounded),
# or for an hour when RESET is empty or makes no sense. DETAIL says why, for an error.
# Returns 1 if that couldn't be saved.
limit_record() { # NAME limit|sign-in|error [RESET-EPOCH] [DETAIL]
  local t until dir
  t="$(date +%s)"
  until=$((t + LIMIT_RETRY))
  if [ -n "${3:-}" ] && [ "$3" -gt $((t - 600)) ] && [ "$3" -le $((t + LIMIT_MAX_RESET)) ]; then
    until=$(($3 > t ? $3 + 60 : t + 60))
  elif limit_active "$1" && [ "$LIMIT_WHY" = "$2" ] && [ "$LIMIT_UNTIL" -gt "$until" ]; then
    until="$LIMIT_UNTIL" # another session read the reset time; this message had none
  fi
  dir="$(limits_dir)"
  mkdir -p "$dir" 2>/dev/null || return 1
  jq -n --arg why "$2" --argjson until "$until" --argjson seen "$t" --arg detail "${4:-}" \
    '{why: $why, until: $until, seen: $seen} + (if $detail == "" then {} else {detail: $detail[0:300]} end)' 2>/dev/null | publish "$dir/$1.json" 2>/dev/null
  limit_active "$1"
}

# A round by NAME that began at SINCE worked: drop its record, unless it was written since.
limit_clear() { # NAME SINCE-EPOCH
  local f
  f="$(limits_dir)/$1.json"
  [ -e "$f" ] || return 0
  jq -e --argjson since "$2" 'type == "object" and (.seen | type) == "number" and .seen > $since' \
    "$f" >/dev/null 2>&1 || rm -f "$f"
}

# ---- Choosing -------------------------------------------------------------------------------

# Reviewer NAME now. Sets RS to ready, limit (until RS_UNTIL), sign-in, error (it failed its
# last round; skipped until RS_UNTIL) or unavailable, and RS_WHY to one line about the last
# three. With "asked", a recorded sign-in problem or error is ignored: the user may just
# have fixed it. Checked in a subshell, so this shell keeps its adapter.
RS="" RS_UNTIL="" RS_WHY=""
reviewer_state() { # NAME [asked]
  local code
  RS=ready RS_UNTIL="" RS_WHY=""
  if limit_active "$1"; then
    if [ "$LIMIT_WHY" = limit ]; then
      RS=limit RS_UNTIL="$LIMIT_UNTIL"
      return 0
    elif [ "${2:-}" != asked ] && [ "$LIMIT_WHY" = error ]; then
      RS=error RS_UNTIL="$LIMIT_UNTIL"
      RS_WHY="failed its last round (${LIMIT_DETAIL:-no detail}); skipped until $(local_clock "$LIMIT_UNTIL")"
      return 0
    elif [ "${2:-}" != asked ]; then
      RS=sign-in RS_UNTIL="$LIMIT_UNTIL" RS_WHY="$(sign_in_words "$1")"
      return 0
    fi
  fi
  # shellcheck disable=SC2034 # read by die: a check that fails here is not a failed round
  RS_WHY="$( (
    ATTEMPT_FILE=""
    load_reviewer "$1"
    reviewer_check
    reviewer_signed_in || exit 3
  ) 2>&1 >/dev/null)" && code=0 || code=$?
  case "$code" in
    0) RS_WHY="" ;;
    3) RS=sign-in RS_WHY="$(sign_in_words "$1")" ;;
    *)
      RS=unavailable
      RS_WHY="$(printf '%s\n' "$RS_WHY" | awk 'NF { print; exit }' | head -c 600)"
      RS_WHY="$(clean_text "${RS_WHY#rex-pair: }")"
      RS_WHY="${RS_WHY%.}"
      ;;
  esac
  return 0
}

# How to sign in to reviewer NAME. Not over SSH: agy, for one, keeps that login apart.
sign_in_words() { # NAME
  local how
  how="$( (load_reviewer "$1" && printf '%s' "$REVIEWER_LOGIN") 2>/dev/null)"
  printf "not signed in: run '%s' in a Rex pane, not over SSH" "${how:-$1}"
}

# Choose who runs next: ASKED, if given, then the order. A reviewer that failed its last
# round is skipped here; only a round started by hand may go back to it (last_resort).
# Sets PICK (empty: nobody can now),
# PICK_SKIPPED (a JSON array of {reviewer, why, until, detail}, those passed over) and, when
# nobody can but some only wait for a limit, PICK_UNTIL (the earliest reset).
PICK="" PICK_SKIPPED="[]" PICK_UNTIL=""
pick_reviewer() { # [ASKED]
  local r list
  reviewer_order
  list="$ORDER"
  [ -z "${1:-}" ] || list="$1,$ORDER"
  PICK="" PICK_SKIPPED="[]" PICK_UNTIL=""
  local seen=","
  for r in ${list//,/ }; do
    case "$seen" in *",$r,"*) continue ;; esac
    seen="$seen$r,"
    if [ "$r" = "${1:-}" ]; then reviewer_state "$r" asked; else reviewer_state "$r"; fi
    if [ "$RS" = ready ]; then
      PICK="$r" PICK_UNTIL=""
      return 0
    fi
    PICK_SKIPPED="$(jq -c --arg r "$r" --arg why "$RS" --arg until "$RS_UNTIL" --arg detail "$RS_WHY" \
      '. + [{reviewer: $r, why: $why, until: (if $until == "" then null else ($until | tonumber) end),
             detail: (if $detail == "" then null else $detail end)}]' <<<"$PICK_SKIPPED")"
    [ "$RS" = limit ] || continue
    if [ -z "$PICK_UNTIL" ] || [ "$RS_UNTIL" -lt "$PICK_UNTIL" ]; then PICK_UNTIL="$RS_UNTIL"; fi
  done
  return 0
}

# No reviewer is ready, but some only failed their last round: a round started by hand (not
# a rerun) tries the first of them again, so one broken run can't lock a reviewer out of a
# review that has no other. Sets PICK, and drops it from PICK_SKIPPED.
last_resort() {
  local r
  [ -z "$PICK" ] || return 0
  r="$(jq -r '[.[] | select(.why == "error")][0].reviewer // empty' <<<"$PICK_SKIPPED")"
  [ -n "$r" ] || return 0
  PICK="$r" PICK_UNTIL=""
  PICK_SKIPPED="$(jq -c --arg r "$r" 'map(select(.reviewer != $r))' <<<"$PICK_SKIPPED")"
  printf 'rex-pair: no other reviewer is free; trying %s again after its failed round.\n' "$r"
}

# "agy (usage limit until 2026-01-31 15:05), codex (codex is not on PATH ...)", from a
# PICK_SKIPPED array on stdin. Only checked names and cleaned text are printed.
skipped_words() {
  local out
  # An assignment, not an argument: bash 3.2 expands {1,32} as braces in "$(...)" there.
  out="$(jq -r '[.[]? | objects
    | select((.reviewer | type) == "string" and (.reviewer | test("^[a-z0-9-]{1,32}$")))
    | .reviewer + " ("
      + (if .why == "limit" then "usage limit"
           + (if (.until | type) == "number" then " until " + (.until | localtime | strftime("%Y-%m-%d %H:%M")) else "" end)
         else (.detail // .why // "?" | tostring) end) + ")"] | join(", ")' 2>/dev/null)"
  clean_text "$out"
}

# An epoch as local YYYY-MM-DD HH:MM.
local_clock() { # EPOCH
  jq -n -r --argjson e "$1" '$e | localtime | strftime("%Y-%m-%d %H:%M")' 2>/dev/null || printf '%s' "$1"
}

# ---- Waiting, only when nobody can run and somebody's limit will reset ---------------------

# Sleep until round (or audit) N of RUN has a reviewer, however long that takes; sets PICK.
# The lock is free meanwhile. $RD/limit-wait.json says what is being waited for, to `wait`,
# `status` and the status line; it counts only while its runner is alive. Called with the
# lock held, returns with it held again.
wait_for_reviewer() { # RUN round|diff [ASKED]
  local rd="$PLANDIR/runs/$1" n said=""
  n="$(next_number "$1" "$2")"
  trap - EXIT
  drop_lock
  while [ -z "$PICK" ]; do
    [ -n "$PICK_UNTIL" ] || die "no reviewer can run: $(skipped_words <<<"$PICK_SKIPPED")."
    jq -n --arg kind "$2" --argjson n "$n" --argjson until "$PICK_UNTIL" --arg runner "$(my_id)" \
      --argjson skipped "$PICK_SKIPPED" \
      '{kind: $kind, n: $n, until_epoch: $until, until: ($until | todate), runner_id: $runner, skipped: $skipped}' |
      publish "$rd/limit-wait.json"
    if [ "$said" != "$PICK_UNTIL" ]; then
      printf 'rex-pair: every reviewer that can run is at its usage limit: %s.\n' "$(skipped_words <<<"$PICK_SKIPPED")"
      printf '  %s %s starts by itself at %s, or sooner if one is free (Ctrl-C ends the wait).\n' \
        "$(kind_word "$2")" "$n" "$(local_clock "$PICK_UNTIL")"
      said="$PICK_UNTIL"
    fi
    [ -z "${REX_PAIR_TEST_LIMIT_GIVEUP:-}" ] || exit 1
    limit_sleep
    pick_reviewer "${3:-}"
  done
  test_pause limit-woke
  trap drop_lock EXIT
  take_lock
  if [ "$(current_run)" != "$1" ] || [ "$(next_number "$1" "$2")" != "$n" ]; then
    printf 'rex-pair: another %s ran during the limit wait; not resuming.\n' "$(kind_word "$2")" >&2
    exit 1
  fi
}

# Sleep in short steps (a laptop may sleep too) until one of the limits in PICK_SKIPPED no
# longer holds, whether its time came or another session cleared it. Returns after
# LIMIT_RECHECK anyway, for a reviewer that was signed in or installed meanwhile.
limit_sleep() {
  local r limited end left step="${REX_PAIR_TEST_LIMIT_STEP:-15}"
  limited="$(jq -r '.[] | select(.why == "limit") | .reviewer' <<<"$PICK_SKIPPED")"
  end=$(($(date +%s) + LIMIT_RECHECK))
  while [ "$(date +%s)" -lt "$end" ]; do
    left=$((PICK_UNTIL - $(date +%s)))
    [ "$left" -ge 1 ] || left=1
    sleep $((left < step ? left : step))
    for r in $limited; do limit_active "$r" || return 0; done
  done
}

# ---- rex-pair reviewers ---------------------------------------------------------------------

cmd_reviewers() {
  [ $# -eq 0 ] || die "reviewers takes no arguments."
  need_basics
  reviewer_order
  local r
  printf 'Order (from %s); each round runs on the first one that is ready:\n' "$(clean_text "$ORDER_SRC")"
  for r in ${ORDER//,/ }; do
    reviewer_state "$r"
    case "$RS" in
      ready) printf '  %-11s ready\n' "$r" ;;
      limit) printf '  %-11s usage limit until %s\n' "$r" "$(local_clock "$RS_UNTIL")" ;;
      sign-in | error) printf '  %-11s %s\n' "$r" "$RS_WHY" ;;
      *) printf "  %-11s can't run: %s\n" "$r" "$RS_WHY" ;;
    esac
  done
}
