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

cmd_open() { # [REPO] [--reviewer NAME] [-- CLAUDE-ARGS...]
  local repo="" reviewer="${REX_PAIR_REVIEWER:-codex}"
  local claude_args=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --reviewer)
        [ $# -ge 2 ] || die "--reviewer needs a name: $(available_reviewers)."
        shift
        reviewer="$1"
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
  load_reviewer "$reviewer"
  reviewer_check
  repo="$(cd -P "${repo:-.}" 2>/dev/null && pwd -P)" || die "no such folder: ${repo:-.}"

  local out sid rb name paneenv=()
  name="$(basename "$repo")"
  # Passed on to the review pane when set here, where rounds run (REX_PAIR_NOTIFY=1 rex-pair open).
  [ -n "${REX_PAIR_NOTIFY+set}" ] && paneenv=("REX_PAIR_NOTIFY=$REX_PAIR_NOTIFY")
  out="$(rex new "$name" -c "$repo" --window review --interactive --json -- \
    env "${LEGACY_ENV_UNSET[@]}" -u REX_PAIR \
    REX_PAIR_REPO="$repo" REX_PAIR_REVIEWER="$reviewer" ${paneenv[@]+"${paneenv[@]}"} "${SHELL:-/bin/sh}" -i)" ||
    die "rex new failed. Is the Rex app running?"
  sid="$(printf '%s' "$out" | jq -r '.session_id // empty' 2>/dev/null)"
  rb="$(printf '%s' "$out" | jq -r '.initial_windows[0].block_ids[0] // empty' 2>/dev/null)"
  [ -n "$sid" ] && [ -n "$rb" ] || die "unexpected output from rex new: $out"

  # ${arr[@]+...}: an empty array under set -u breaks bash 3.2.
  rex split -s "$sid" -b "$rb" --split=left --ratio 50 -c "$repo" --interactive --label claude -- \
    env "${LEGACY_ENV_UNSET[@]}" \
    REX_PAIR=1 REX_PAIR_SESSION="$sid" REX_PAIR_PANE="$rb" REX_PAIR_REPO="$repo" \
    claude ${claude_args[@]+"${claude_args[@]}"} >/dev/null ||
    die "rex split failed; the review pane is open in session $sid, but Claude isn't."

  printf 'rex-pair: Rex session %s: Claude on the left, the %s review pane on the right.\n' "$name" "$reviewer"
  rex "do" session.select session_id="$sid" >/dev/null 2>&1 ||
    printf 'Switch to it in the Rex app (or turn on Remote Control in Rex Settings > General so rex-pair can switch for you).\n'
}
