# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# `rex-pair open`: a new Rex session with Claude Code on the left and the review pane on
# the right.
#
# Both panes start without codex-review (v5) variables, so only the rex-pair rule and gate
# can switch on. Only the Claude pane gets REX_PAIR=1; the review pane gets the repo and
# reviewer that `review --start` reads. Commands are argv arrays all the way to rex.

# The codex-review (v5) variables: removed from both panes.
LEGACY_ENV_UNSET=(-u CODEX_REVIEW -u CODEX_REVIEW_SESSION -u CODEX_REVIEW_PANE -u CODEX_REVIEW_REPO)

cmd_open() { # [REPO] [--reviewer NAME] [--name NAME] [--greenlight [--fallback LIST|none] [--max N] | --greenlight --lane N] [-- CLAUDE-ARGS...]
  local repo="" reviewer="${REX_PAIR_REVIEWER:-codex}" has_reviewer=0 lane=""
  local claude_args=() green=0 fallback="" max="" sname="" has_sname=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --reviewer)
        [ $# -ge 2 ] || die "--reviewer needs a name: $(available_reviewers)."
        shift
        reviewer="$1"
        has_reviewer=1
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
  local fbsrc=--fallback
  if [ -n "$lane" ]; then
    [ "$green" = 1 ] || die "--lane only works with --greenlight."
    [ -z "$max" ] || die "a lane has no --max: it keeps taking items."
    [ "$has_reviewer" = 0 ] && [ -z "$fallback" ] ||
      die "a lane's reviewer and fallback come from lanes in .hopper/conductor.json; drop --reviewer and --fallback."
    [ "$has_sname" = 0 ] || die "a lane's session is named lane-<repo>-<n>; drop --name."
    case "$lane" in '' | *[!0-9]* | 0*) die "--lane must be a lane number from 1 to 20: $lane" ;; esac
    { [ "${#lane}" -le 2 ] && [ "$lane" -le 20 ]; } || die "--lane must be a lane number from 1 to 20: $lane"
    repo="$(cd -P "${repo:-.}" 2>/dev/null && pwd -P)" || die "no such folder: ${repo:-.}"
    lane_settings "$repo" "$lane"
    reviewer="$LANE_REVIEWER" fallback="$LANE_FALLBACK" fbsrc=".hopper/conductor.json lanes.fallback"
    session_name_check "$LANE_NAME"
    has_sname=1 sname="$LANE_NAME"
    claude_name_clash ${claude_args[@]+"${claude_args[@]}"}
    claude_args=(--name "$OPEN_NAME" ${claude_args[@]+"${claude_args[@]}"} "$LANE_PROMPT")
  fi
  load_reviewer "$reviewer"
  reviewer_check
  if [ "$has_sname" = 1 ] && [ -z "$lane" ]; then
    session_name_check "$sname"
    claude_name_clash ${claude_args[@]+"${claude_args[@]}"}
    claude_args=(--name "$OPEN_NAME" ${claude_args[@]+"${claude_args[@]}"})
  fi
  local greenenv=()
  if [ "$green" = 1 ]; then
    greenlight_setup "$reviewer" "$fallback" "$max" "$fbsrc"
    if [ -n "$lane" ]; then
      greenenv=(REX_PAIR_GREENLIGHT=1 "REX_PAIR_FALLBACK=$GL_FALLBACK" "REX_PAIR_LANE=$lane" "REX_PAIR_LANE_REPO=$LANE_REPO")
    else
      greenenv=(REX_PAIR_GREENLIGHT=1 "REX_PAIR_FALLBACK=$GL_FALLBACK" "REX_PAIR_GREENLIGHT_MAX=$GL_MAX")
    fi
    # Unattended plan approval needs auto mode for the other tools, never a bypass.
    greenlight_mode_check ${claude_args[@]+"${claude_args[@]}"}
    [ "$GL_HAS_MODE" = 1 ] || claude_args=(--permission-mode auto ${claude_args[@]+"${claude_args[@]}"})
  else
    [ -z "$fallback" ] || die "--fallback only works with --greenlight."
    [ -z "$max" ] || die "--max only works with --greenlight."
  fi
  repo="$(cd -P "${repo:-.}" 2>/dev/null && pwd -P)" || die "no such folder: ${repo:-.}"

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
  app="$(reviewer_app "$reviewer")"
  if [ -n "$app" ] && [ "${REX_PAIR_PROGRAM_STATUS:-auto}" != never ]; then
    # shellcheck disable=SC2016 # expanded by that sh, from its own arguments
    chip=(/bin/sh -c 'printf "\033]7501;state=idle:app=%s\033\134" "$1"; shift; exec "$@"' rex-pair-pane "$app")
  fi
  # The review pane reruns a round that hits a usage limit on the next reviewer in
  # REX_PAIR_FALLBACK. It always gets the fallback open resolved, none included, so a
  # ${VAR:-default} line in the pane's shell profile can't replace it. With greenlight,
  # that's GL_FALLBACK; otherwise REX_PAIR_FALLBACK, checked, when it is set.
  [ -n "$lane" ] && paneenv=(${paneenv[@]+"${paneenv[@]}"} "REX_PAIR_LANE=$lane" "REX_PAIR_LANE_REPO=$LANE_REPO")
  if [ "$green" = 1 ]; then
    paneenv=(${paneenv[@]+"${paneenv[@]}"} "REX_PAIR_FALLBACK=$GL_FALLBACK")
  elif [ -n "${REX_PAIR_FALLBACK:-}" ]; then
    local fbl
    fbl="$(fallback_without "$reviewer" "$REX_PAIR_FALLBACK")"
    [ "$fbl" = none ] || fallback_check "$reviewer" "$fbl" REX_PAIR_FALLBACK
    paneenv=(${paneenv[@]+"${paneenv[@]}"} "REX_PAIR_FALLBACK=$fbl")
  fi
  out="$(rex new "$name" -c "$repo" --window review --interactive --json -- \
    env "${LEGACY_ENV_UNSET[@]}" -u REX_PAIR \
    REX_PAIR_REPO="$repo" REX_PAIR_REVIEWER="$reviewer" ${paneenv[@]+"${paneenv[@]}"} \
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

  printf 'rex-pair: Rex session %s: Claude on the left, the %s review pane on the right.\n' "$name" "$reviewer"
  if [ -n "$lane" ]; then
    printf 'rex-pair: lane %s of %s (reviewer %s, fallback %s); it keeps taking items.\n' \
      "$lane" "$LANE_REPO" "$reviewer" "$(fallback_words "$GL_FALLBACK")"
  elif [ "$green" = 1 ]; then
    printf 'rex-pair: greenlight on (fallback %s, up to %s issues).\n' "$(fallback_words "$GL_FALLBACK")" "$GL_MAX"
  fi
  rex "do" session.select session_id="$sid" >/dev/null 2>&1 ||
    printf 'Switch to it in the Rex app (or turn on Remote Control in Rex Settings > General so rex-pair can switch for you).\n'
}

# Greenlight's settings, all checked before Rex is touched. Sets GL_FALLBACK and GL_MAX.
GL_FALLBACK="" GL_MAX="" GL_HAS_MODE=0
greenlight_setup() { # REVIEWER FALLBACK MAX [SOURCE]
  install_paths
  { [ -f "$SETTINGS" ] && settings_has_approve_hook "$SETTINGS"; } ||
    die "greenlight needs the plan-approval hook in $SETTINGS: run $(sh_quote "$REX_PAIR_SELF") install (or ./install.sh) first."
  GL_MAX="${3:-3}"
  case "$GL_MAX" in '' | *[!0-9]* | 0*) die "--max must be a number of issues from 1 to 20: $GL_MAX" ;; esac
  { [ "${#GL_MAX}" -le 2 ] && [ "$GL_MAX" -le 20 ]; } || die "--max must be a number of issues from 1 to 20: $GL_MAX"
  # --fallback first; then REX_PAIR_FALLBACK from the environment, checked; then a default.
  local src="${4:---fallback}"
  GL_FALLBACK="$2"
  if [ -z "$GL_FALLBACK" ] && [ -n "${REX_PAIR_FALLBACK:-}" ]; then
    GL_FALLBACK="$(fallback_without "$1" "$REX_PAIR_FALLBACK")" src=REX_PAIR_FALLBACK
    # A list that named only this reviewer leaves nothing: greenlight's default applies.
    [ "$GL_FALLBACK" = none ] && [ "$REX_PAIR_FALLBACK" != none ] && GL_FALLBACK="" src=--fallback
  fi
  if [ -z "$GL_FALLBACK" ]; then
    if [ "$1" = claude ]; then GL_FALLBACK=codex; else GL_FALLBACK=claude; fi
  fi
  [ "$GL_FALLBACK" = none ] && return 0
  fallback_check "$1" "$GL_FALLBACK" "$src"
}

# REX_PAIR_FALLBACK usually comes from the shell profile, set once for every session, so
# the reviewer picked for this one is left out of it (an explicit --fallback that names
# it is still refused). A list left empty is none; anything that isn't a list is kept as
# it is, for fallback_check to refuse.
fallback_without() { # REVIEWER LIST
  case ",$2," in *,none,*) [ "$2" = none ] || {
    printf '%s' "$2" # none mixed in: kept for fallback_check to refuse
    return 0
  } ;; esac
  fallback_list_ok "$2" || {
    printf '%s' "$2"
    return 0
  }
  local out
  out="$(printf '%s' "$2" | tr ',' '\n' | grep -Fxv -- "$1" | paste -sd, -)"
  printf '%s' "${out:-none}"
}

# "codex, then claude" for a fallback list.
fallback_words() { # LIST
  printf '%s' "$1" | sed 's/,/, then /g'
}

# A fallback list names up to 8 other reviewers, in order, each once, each able to run
# here; or it is none, alone. SOURCE says where it came from (--fallback or
# REX_PAIR_FALLBACK), for the message.
fallback_check() { # REVIEWER LIST SOURCE
  local fb why seen="," old_ifs reviewer="$1" src="$3"
  case ",$2," in
    ,none,) return 0 ;;
    *,none,*) die "$3 can't mix none with reviewers: $(clean_text "$2"). Use none alone." ;;
  esac
  fallback_list_ok "$2" ||
    die "$3 must be a reviewer, or up to 8 separated by commas (like codex,claude), or none: $(clean_text "$2")"
  old_ifs="$IFS"
  IFS=,
  # shellcheck disable=SC2086 # split on commas; checked above to hold only [a-z0-9-]
  set -- $2
  IFS="$old_ifs"
  for fb in "$@"; do
    [ -f "$LIB_DIR/reviewers/$fb.sh" ] ||
      die "$src names an unknown reviewer: $fb. Choose from: $(available_reviewers)."
    [ "$fb" != "$reviewer" ] ||
      die "$src must not name the reviewer itself ($reviewer). Choose others from: $(available_reviewers), or none."
    case "$seen" in *",$fb,"*) die "$src names $fb twice." ;; esac
    seen="$seen$fb,"
    # Load and check it in a subshell, so this shell keeps the main reviewer's adapter.
    why="$( (load_reviewer "$fb" && reviewer_check) 2>&1 >/dev/null)" ||
      die "the fallback reviewer $fb can't run here (${why#rex-pair: }). Choose another with $src, or none."
  done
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
