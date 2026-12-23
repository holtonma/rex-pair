# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# `rex-pair open`: a new Rex session with Claude Code on the left and the review pane on
# the right.
#
# Both panes start without codex-review (v5) variables, so only the rex-pair rule and gate
# can switch on. Only the Claude pane gets REX_PAIR=1; the review pane gets the repo and
# reviewer order that `review` reads. Commands are argv arrays all the way to rex.

# The codex-review (v5) variables: removed from both panes.
LEGACY_ENV_UNSET=(-u CODEX_REVIEW -u CODEX_REVIEW_SESSION -u CODEX_REVIEW_PANE -u CODEX_REVIEW_REPO)

cmd_open() { # [REPO] [--reviewers LIST | --reviewer NAME [--fallback LIST|none]] [--name NAME] [--greenlight [--max N | --lane N]] [-- CLAUDE-ARGS...]
  local repo="" reviewer="" reviewers="" lane=""
  local claude_args=() green=0 fallback="" max="" sname="" has_sname=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --reviewer)
        [ $# -ge 2 ] || die "--reviewer needs a name: $(available_reviewers)."
        shift
        reviewer="$1"
        ;;
      --reviewers)
        [ $# -ge 2 ] || die "--reviewers needs a list in order, like codex,claude."
        shift
        reviewers="$1"
        ;;
      --lane)
        [ $# -ge 2 ] || die "--lane needs a lane number (1-20)."
        shift
        lane="$1"
        ;;
      --name)
        [ $# -ge 2 ] || die "--name needs a session name, e.g. --name myrepo-feature."
        shift
        sname="$1"
        has_sname=1
        ;;
      --greenlight) green=1 ;;
      --fallback)
        [ $# -ge 2 ] || die "--fallback needs a reviewer, a list like codex,claude, or none."
        shift
        fallback="$1"
        ;;
      --max)
        [ $# -ge 2 ] || die "--max needs a number of issues (1-20)."
        shift
        max="$1"
        ;;
      --)
        shift
        claude_args=("$@")
        break
        ;;
      -*) die "unknown option for open: $1 (see --help)" ;;
      *)
        [ -z "$repo" ] || die "open takes one repo folder; got $repo and $1."
        repo="$1"
        ;;
    esac
    shift
  done
  need_basics
  command -v rex >/dev/null 2>&1 || die "the rex command is not on PATH. Install Rex first: https://www.superlogical.com/rex"
  if [ -n "$lane" ]; then
    [ "$green" = 1 ] || die "--lane only works with --greenlight."
    [ -z "$max" ] || die "a lane has no --max: it keeps taking items."
    [ -z "$reviewers$reviewer$fallback" ] ||
      die "a lane's reviewers come from lanes in .hopper/conductor.json; drop --reviewers, --reviewer and --fallback."
    [ "$has_sname" = 0 ] || die "a lane's session is named lane-<repo>-<n>; drop --name."
    case "$lane" in '' | *[!0-9]* | 0*) die "--lane must be a lane number from 1 to 20: $lane" ;; esac
    { [ "${#lane}" -le 2 ] && [ "$lane" -le 20 ]; } || die "--lane must be a lane number from 1 to 20: $lane"
    repo="$(open_folder "${repo:-.}")" || exit
    lane_settings "$repo" "$lane"
    session_name_check "$LANE_NAME"
    has_sname=1 sname="$LANE_NAME"
    claude_name_clash ${claude_args[@]+"${claude_args[@]}"}
    claude_args=(--name "$OPEN_NAME" ${claude_args[@]+"${claude_args[@]}"} "$LANE_PROMPT")
  fi
  [ -n "$lane" ] || open_order "$reviewers" "$reviewer" "$fallback"
  order_check "$reviewer"
  if [ "$has_sname" = 1 ] && [ -z "$lane" ]; then
    session_name_check "$sname"
    claude_name_clash ${claude_args[@]+"${claude_args[@]}"}
    claude_args=(--name "$OPEN_NAME" ${claude_args[@]+"${claude_args[@]}"})
  fi
  local greenenv=()
  if [ "$green" = 1 ]; then
    greenlight_setup "$max"
    if [ -n "$lane" ]; then
      greenenv=(REX_PAIR_GREENLIGHT=1 "REX_PAIR_LANE=$lane" "REX_PAIR_LANE_REPO=$LANE_REPO")
    else
      greenenv=(REX_PAIR_GREENLIGHT=1 "REX_PAIR_GREENLIGHT_MAX=$GL_MAX")
    fi
    # Unattended plan approval needs auto mode for the other tools, never a bypass.
    greenlight_mode_check ${claude_args[@]+"${claude_args[@]}"}
    [ "$GL_HAS_MODE" = 1 ] || claude_args=(--permission-mode auto ${claude_args[@]+"${claude_args[@]}"})
  else
    [ -z "$max" ] || die "--max only works with --greenlight."
  fi
  repo="$(open_folder "${repo:-.}")" || exit

  local out sid rb name app paneenv=() chip=()
  name="$(basename "$repo")"
  [ "$has_sname" = 1 ] && name="$OPEN_NAME"
  # Passed on to the review pane when set here, where rounds run (REX_PAIR_NOTIFY=1 rex-pair open).
  [ -n "${REX_PAIR_NOTIFY+set}" ] && paneenv=("REX_PAIR_NOTIFY=$REX_PAIR_NOTIFY")
  [ -n "${REX_PAIR_PROGRAM_STATUS+set}" ] &&
    paneenv=(${paneenv[@]+"${paneenv[@]}"} "REX_PAIR_PROGRAM_STATUS=$REX_PAIR_PROGRAM_STATUS")
  # Each reviewer's model and effort, checked here so a bad one stops open before rex.
  local v
  for v in REX_PAIR_AGY_MODEL REX_PAIR_AGY_CLAUDE_MODEL REX_PAIR_CODEX_MODEL REX_PAIR_CLAUDE_MODEL; do
    [ -n "${!v:-}" ] || continue
    reviewer_opt_check "$v" "${!v}" model
    paneenv=(${paneenv[@]+"${paneenv[@]}"} "$v=${!v}")
  done
  for v in REX_PAIR_AGY_EFFORT REX_PAIR_AGY_CLAUDE_EFFORT REX_PAIR_CODEX_EFFORT REX_PAIR_CLAUDE_EFFORT; do
    [ -n "${!v:-}" ] || continue
    reviewer_opt_check "$v" "${!v}" effort low medium high xhigh max
    paneenv=(${paneenv[@]+"${paneenv[@]}"} "$v=${!v}")
  done
  # The review pane's chip in Rex: its shell starts after one program status report (OSC 7501)
  # naming the reviewer. Claude's pane needs none; Claude Code reports its own. The script is a
  # fixed literal; the app ID comes in as $1 (\134 is the backslash that ends the sequence).
  app="$(reviewer_app "${ORDER%%,*}")"
  if [ -n "$app" ] && [ "${REX_PAIR_PROGRAM_STATUS:-auto}" != never ]; then
    # shellcheck disable=SC2016 # expanded by that sh, from its own arguments
    chip=(/bin/sh -c 'printf "\033]7501;state=idle:app=%s\033\134" "$1"; shift; exec "$@"' rex-pair-pane "$app")
  fi
  # The review pane gets the whole order, under a name that wins over REX_PAIR_REVIEWER and
  # REX_PAIR_FALLBACK lines in its shell's profile.
  [ -n "$lane" ] && paneenv=(${paneenv[@]+"${paneenv[@]}"} "REX_PAIR_LANE=$lane" "REX_PAIR_LANE_REPO=$LANE_REPO")
  out="$(rex new "$name" -c "$repo" --window review --interactive --json -- \
    env "${LEGACY_ENV_UNSET[@]}" -u REX_PAIR \
    REX_PAIR_REPO="$repo" REX_PAIR_REVIEWERS="$ORDER" ${paneenv[@]+"${paneenv[@]}"} \
    ${chip[@]+"${chip[@]}"} "${SHELL:-/bin/sh}" -i)" ||
    die "rex new failed. Is the Rex app running?"
  sid="$(printf '%s' "$out" | jq -r '.session_id // empty' 2>/dev/null)"
  rb="$(printf '%s' "$out" | jq -r '.initial_windows[0].block_ids[0] // empty' 2>/dev/null)"
  [ -n "$sid" ] && [ -n "$rb" ] || die "unexpected output from rex new: $out"

  # ${arr[@]+...}: an empty array under set -u breaks bash 3.2.
  rex split -s "$sid" -b "$rb" --split=left --ratio 50 -c "$repo" --interactive -- \
    env "${LEGACY_ENV_UNSET[@]}" \
    REX_PAIR=1 REX_PAIR_SESSION="$sid" REX_PAIR_PANE="$rb" REX_PAIR_REPO="$repo" \
    ${greenenv[@]+"${greenenv[@]}"} \
    claude ${claude_args[@]+"${claude_args[@]}"} >/dev/null ||
    die "rex split failed; the review pane is open in session $sid, but Claude isn't."

  printf 'rex-pair: Rex session %s: Claude on the left, the review pane on the right.\n' "$name"
  printf 'rex-pair: reviewers: %s (each round runs on the first one free).\n' "$(order_words "$ORDER")"
  if [ -n "$lane" ]; then
    printf 'rex-pair: lane %s of %s; it keeps taking items.\n' "$lane" "$LANE_REPO"
  elif [ "$green" = 1 ]; then
    printf 'rex-pair: greenlight on (up to %s issues).\n' "$GL_MAX"
  fi
  rex "do" session.select session_id="$sid" >/dev/null 2>&1 ||
    printf 'Switch to it in the Rex app (or turn on Remote Control in Rex Settings > General so rex-pair can switch for you).\n'
}

# Greenlight's settings, all checked before Rex is touched. Sets GL_MAX.
GL_MAX="" GL_HAS_MODE=0
greenlight_setup() { # MAX
  install_paths
  { [ -f "$SETTINGS" ] && settings_has_approve_hook "$SETTINGS"; } ||
    die "greenlight needs the plan-approval hook in $SETTINGS: run $(sh_quote "$REX_PAIR_SELF") install (or ./install.sh) first."
  GL_MAX="${1:-3}"
  case "$GL_MAX" in '' | *[!0-9]* | 0*) die "--max must be a number of issues from 1 to 20: $GL_MAX" ;; esac
  { [ "${#GL_MAX}" -le 2 ] && [ "$GL_MAX" -le 20 ]; } || die "--max must be a number of issues from 1 to 20: $GL_MAX"
}

# The session's reviewer order, from open's options and the environment. Sets ORDER.
open_order() { # REVIEWERS REVIEWER FALLBACK
  if [ -n "$1" ]; then
    [ -z "$2$3" ] || die "--reviewers is the whole order; drop --reviewer and --fallback."
    order_set "$1" --reviewers
    return 0
  fi
  reviewer_order
  if [ -n "$3" ]; then
    [ -z "$2" ] || order_set "$2" --reviewer
    order_then "$3" --fallback
  elif [ -n "$2" ]; then
    # Alone: this one first, then the usual order (nothing more when that is turned off).
    local rest="$ORDER"
    [ "${REX_PAIR_REVIEWERS:-}${REX_PAIR_FALLBACK:-}" != none ] || rest=none
    order_set "$2" --reviewer
    order_then "$rest" "$ORDER_SRC"
  fi
}

# Check ORDER before Rex is touched. A name that doesn't exist is refused, and so is a
# reviewer asked for by name (ASKED) that can't run. Any other that can't run now is only
# mentioned, since rounds skip it; but somebody must be able to.
# The real path of the folder given to open, or a message naming it as given.
open_folder() { # PATH
  (cd -P "$1" 2>/dev/null && pwd -P) || die "no such folder: $(clean_text "$1")"
}

order_check() { # [ASKED]
  local r usable=""
  for r in ${ORDER//,/ }; do
    [ -f "$LIB_DIR/reviewers/$r.sh" ] ||
      die "unknown reviewer: $r (from $ORDER_SRC). Choose from: $(available_reviewers)."
  done
  for r in ${ORDER//,/ }; do
    reviewer_state "$r"
    case "$RS" in
      ready) usable=1 ;;
      limit)
        usable=1
        printf 'rex-pair: %s is at its usage limit until %s; rounds skip it until then.\n' "$r" "$(local_clock "$RS_UNTIL")"
        ;;
      error)
        usable=1
        printf 'rex-pair: %s %s.\n' "$r" "$RS_WHY"
        ;;
      *)
        [ "$r" != "${1:-}" ] || die "the reviewer $r can't run here: $RS_WHY"
        printf 'rex-pair: rounds skip %s for now: %s\n' "$r" "$RS_WHY"
        ;;
    esac
  done
  [ -n "$usable" ] || die "no reviewer can run here; fix one of the above, or choose others with --reviewers."
}

# Refuse any permission bypass; note whether a permission mode was given (GL_HAS_MODE).
greenlight_mode_check() { # CLAUDE-ARGS...
  GL_HAS_MODE=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --dangerously-skip-permissions | --allow-dangerously-skip-permissions)
        die "greenlight keeps Claude's permission checks: $1 isn't allowed with --greenlight."
        ;;
      --permission-mode=*)
        GL_HAS_MODE=1
        [ "${1#--permission-mode=}" != bypassPermissions ] ||
          die "greenlight keeps Claude's permission checks: bypassPermissions isn't allowed with --greenlight."
        ;;
      --permission-mode)
        GL_HAS_MODE=1
        [ "${2:-}" != bypassPermissions ] ||
          die "greenlight keeps Claude's permission checks: bypassPermissions isn't allowed with --greenlight."
        ;;
    esac
    shift
  done
}

# The session name for Rex and Claude: lowercased, then 1-64 of a-z, 0-9 and -, not
# starting with - (rex new would read it as a flag). Sets OPEN_NAME.
OPEN_NAME=""
session_name_check() { # NAME
  local n
  # The x keeps a trailing newline from being dropped by $(...), so it is refused.
  n="$(printf '%sx' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  n="${n%x}"
  # Bytes, under the C locale: a non-ASCII letter never counts as a-z.
  if [ "$(printf '%s' "$n" | LC_ALL=C wc -c | tr -d ' ')" -gt 64 ] ||
    ! printf '%s' "$n" | LC_ALL=C grep -Eqx '[a-z0-9][a-z0-9-]*' ||
    [ "$(printf '%s' "$n" | wc -l | tr -d ' ')" != 0 ]; then
    die "--name must be 1-64 characters from a-z, 0-9 and -, not starting with -: $1"
  fi
  OPEN_NAME="$n"
}

# open --name names Claude's session too, so a name among the Claude args would differ.
claude_name_clash() { # CLAUDE-ARGS...
  local a
  for a in "$@"; do
    case "$a" in
      -n | --name | --name=*) die "give the session name once, with open --name (not $a after --)." ;;
    esac
  done
}
