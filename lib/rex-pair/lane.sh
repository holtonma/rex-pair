# shellcheck shell=bash disable=SC2153,SC2154,SC2034 # LANE_* are read by open.sh
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# Release-train lanes: greenlight sessions that keep taking items in one repo.
#
# `open --greenlight --lane N` reads the lane settings from hopper (lane_settings).
# `handoff`, run in a lane's review pane, gives Claude a clean context for the next item:
# it waits until Claude's pane is idle and hopper has an item, then sends /clear and the
# lane prompt. Claude claims the item itself, after /clear.

LANE_PROMPT="rex-pair lane: take the next item."
LANE_REPO="" LANE_NAME=""

# The repo part of OWNER/REPO, fit for a session name: a-z, 0-9 and single dashes.
lane_repo_part() { # OWNER/REPO
  local p
  p="$(printf '%s' "${1#*/}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9' '-' |
    tr -s '-' | sed 's/^-*//; s/-*$//')"
  printf '%s' "${p:-repo}"
}

# The lane's session name: lane-<repo>-<n>, cut to 64 characters.
lane_name() { # OWNER/REPO N
  local part tail="-$2" keep
  part="$(lane_repo_part "$1")"
  keep=$((64 - 5 - ${#tail}))
  part="$(printf '%s' "${part:0:$keep}" | sed 's/-*$//')"
  printf 'lane-%s%s' "${part:-repo}" "$tail"
}

# Read lanes from the repo's .hopper/conductor.json, through hopper (which reads it from the
# default branch on GitHub and validates it). Sets LANE_REPO, LANE_NAME and ORDER: from
# lanes.reviewers, a list, or else lanes.reviewer, then lanes.fallback.
lane_settings() { # REPO-DIR N
  command -v hopper >/dev/null 2>&1 || die "a lane needs the hopper command on PATH."
  local out code count errf err list src
  # stdout alone is the JSON; stderr (a warning, say) is shown only when hopper fails.
  errf="$(mktemp "${TMPDIR:-/tmp}/rex-pair-hopper.XXXXXX")" || die "cannot create a temp file."
  out="$(cd "$1" && hopper train settings --json 2>"$errf")" && code=0 || code=$?
  err="$(awk 'NF { print; exit }' "$errf" | cut -c 1-300)"
  rm -f "$errf"
  [ "$code" = 0 ] ||
    die "hopper couldn't read this repo's lane settings: $(clean_text "${err:-$(printf '%s' "$out" | awk 'NF { print; exit }' | cut -c 1-300)}")"
  LANE_REPO="$(printf '%s' "$out" | jq -r '.repo // empty | strings' 2>/dev/null)"
  printf '%s' "$LANE_REPO" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' ||
    die "unexpected output from hopper train settings: $(clean_text "$(printf '%s' "$out" | head -c 200)")"
  printf '%s' "$out" | jq -e '.settings.lanes | type == "object"' >/dev/null 2>&1 ||
    die "$LANE_REPO has no lanes in .hopper/conductor.json; add lanes (count, reviewers) there."
  count="$(printf '%s' "$out" | jq -r '.settings.lanes.count | numbers | floor' 2>/dev/null)"
  case "$count" in '' | *[!0-9]*) die "lanes.count in $LANE_REPO's .hopper/conductor.json isn't a number." ;; esac
  [ "$2" -le "$count" ] || die "$LANE_REPO has $count lane(s) in .hopper/conductor.json; --lane $2 is more."
  src="$LANE_REPO's .hopper/conductor.json"
  list="$(printf '%s' "$out" | jq -r '.settings.lanes
    | if .reviewers != null then .reviewers
      elif (.reviewer | type) == "string" then [.reviewer] + (.fallback // [])
      else [] end
    | if type == "array" and all(.[]; type == "string") then join(",") else "?" end' 2>/dev/null)" || list="?"
  [ "$list" != "?" ] || die "lanes.reviewers (or lanes.reviewer and lanes.fallback) in $src must be a list of reviewers."
  [ -n "$list" ] || die "lanes.reviewers is missing from $src."
  order_set "${list%,none}" "lanes.reviewers in $src"
  LANE_NAME="$(lane_name "$LANE_REPO" "$2")"
}

# Whether Claude's pane says it is idle: the root program status record is idle or done.
# Any other state (working, blocked, one Rex adds later), no record, or a failed call is not.
lane_pane_idle() { # SESSION BLOCK
  local st
  st="$(rex block call -s "$1" -b "$2" program_status '{}' 2>/dev/null |
    jq -r '[.records[]? | select(has("id") | not)][0].state // empty' 2>/dev/null)"
  LANE_PANE_STATE="${st:-unknown}"
  [ "$st" = idle ] || [ "$st" = "done" ]
}
LANE_PANE_STATE=""

# Wait until Claude's pane is idle on two reads a step apart, up to LIMIT seconds.
lane_wait_idle() { # SESSION BLOCK LIMIT STEP
  local t=0 seen=0 said=""
  while :; do
    if lane_pane_idle "$1" "$2"; then
      seen=$((seen + 1))
      [ "$seen" -ge 2 ] && return 0
    else
      seen=0
      if [ "$said" != "$LANE_PANE_STATE" ]; then
        printf "rex-pair: waiting for Claude's pane to be idle (it is %s).\n" "$(clean_text "$LANE_PANE_STATE")"
        said="$LANE_PANE_STATE"
      fi
    fi
    [ "$t" -lt "$3" ] || return 1
    sleep "$4"
    t=$((t + $4))
  done
}

# Type TEXT into Claude's pane and press enter.
lane_send() { # SESSION BLOCK TEXT
  rex send -s "$1" -b "$2" "$3" >/dev/null && rex send-key -s "$1" -b "$2" enter >/dev/null
}

cmd_handoff() { # --session SESSION --pane BLOCK
  local sid="" block=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --session | --pane)
        [ $# -ge 2 ] || die "$1 needs a value."
        if [ "$1" = --session ]; then sid="$2"; else block="$2"; fi
        shift
        ;;
      *) die "unknown option for handoff: $1 (see --help)" ;;
    esac
    shift
  done
  local repo="${REX_PAIR_LANE_REPO:-}"
  [ -n "$repo" ] || die "handoff runs in a lane's review pane (rex-pair open --greenlight --lane N sets it up)."
  printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || die "REX_PAIR_LANE_REPO must be OWNER/REPO: $(clean_text "$repo")"
  printf '%s' "$sid" | grep -Eq '^session:[A-Za-z0-9-]+$' || die "handoff needs --session session:<id> (Claude's \$REX_PAIR_SESSION)."
  printf '%s' "$block" | grep -Eq '^block:[A-Za-z0-9-]+$' || die "handoff needs --pane block:<id> (Claude's \$REX_BLOCK)."
  need_basics
  command -v rex >/dev/null 2>&1 || die "the rex command is not on PATH."
  command -v hopper >/dev/null 2>&1 || die "a lane needs the hopper command on PATH."
  local idle="${REX_PAIR_HANDOFF_IDLE:-1800}" poll="${REX_PAIR_LANE_POLL:-600}" step="${REX_PAIR_TEST_HANDOFF_STEP:-2}"
  case "$idle" in '' | *[!0-9]*) die "REX_PAIR_HANDOFF_IDLE must be a number of seconds: $idle" ;; esac
  case "$poll" in '' | *[!0-9]*) die "REX_PAIR_LANE_POLL must be a number of seconds: $poll" ;; esac
  case "$step" in '' | *[!0-9]*) step=2 ;; esac
  local gave_up="rex-pair: Claude's pane did not go idle in $idle s; nothing was sent. When it is idle, run this again."

  lane_wait_idle "$sid" "$block" "$idle" "$step" || {
    printf '%s\n' "$gave_up" >&2
    return 1
  }
  # Something to take? Read-only: Claude claims it after /clear.
  local out code said=""
  while :; do
    out="$(hopper lane next "$repo" --json 2>&1)" && code=0 || code=$?
    [ "$code" = 0 ] && break
    if [ "$code" = 3 ]; then
      [ -n "$said" ] || printf 'rex-pair: nothing to take in %s; checking every %s s (Ctrl-C stops the lane).\n' "$repo" "$poll"
      said=1
    else
      printf 'rex-pair: hopper lane next failed: %s; trying again in %s s.\n' \
        "$(clean_text "$(printf '%s' "$out" | awk 'NF { print; exit }' | cut -c 1-300)")" "$poll"
    fi
    sleep "$poll"
  done
  printf 'rex-pair: next in %s: %s\n' "$repo" "$(clean_text "$(printf '%s' "$out" | jq -r '.ref // "?"' 2>/dev/null)")"
  # A person may have typed meanwhile: idle again before anything is sent.
  lane_wait_idle "$sid" "$block" "$idle" "$step" || {
    printf '%s\n' "$gave_up" >&2
    return 1
  }
  lane_send "$sid" "$block" /clear || die "rex send failed; nothing more was sent."
  sleep "$step"
  lane_wait_idle "$sid" "$block" "$idle" "$step" || {
    printf "rex-pair: Claude's pane did not go idle after /clear; send the lane prompt yourself: %s\n" "$LANE_PROMPT" >&2
    return 1
  }
  lane_send "$sid" "$block" "$LANE_PROMPT" || die "rex send failed after /clear; send the lane prompt yourself: $LANE_PROMPT"
  printf 'rex-pair: sent /clear and "%s" to Claude.\n' "$LANE_PROMPT"
}
