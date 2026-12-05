# shellcheck shell=bash
# Sourced by bin/rex-pair. What the review pane shows around a round: a header when it
# starts and a verdict banner when it ends, plus the sanitizing of everything that came
# from a file or a reviewer. Display only: nothing here is read back by rex-pair.
#
# Colors only on a TTY (REX_PAIR_COLOR=always|never|auto overrides that), never with
# NO_COLOR set or TERM=dumb. Escape codes come only from the literals in style_init.

# Defaults, so a banner printed before style_init (an early exit) can't trip set -u.
C_SHIP="" C_HOLD="" C_BAD="" C_HEAD="" C_RESET="" RULE_CH="=" SEP="-" WIDTH=80 PSTATUS=0

style_init() {
  local color=0 loc w=""
  # Rex's Program Status Protocol (OSC 7501): only in a Rex pane on a terminal, unless asked.
  case "${REX_PAIR_PROGRAM_STATUS:-auto}" in
    always) PSTATUS=1 ;;
    never) PSTATUS=0 ;;
    *) PSTATUS=0 && [ -t 1 ] && [ -n "${REX_BLOCK:-}" ] && PSTATUS=1 ;;
  esac
  case "${REX_PAIR_COLOR:-auto}" in
    always) color=1 ;;
    never) color=0 ;;
    *) [ -t 1 ] && color=1 ;;
  esac
  [ -n "${NO_COLOR:-}" ] && color=0
  [ "${TERM:-}" = dumb ] && color=0
  if [ "$color" = 1 ]; then
    C_SHIP=$'\033[1;32m' C_HOLD=$'\033[1;33m' C_BAD=$'\033[1;31m' C_HEAD=$'\033[2;36m'
    C_RESET=$'\033[0m'
  else
    C_SHIP="" C_HOLD="" C_BAD="" C_HEAD="" C_RESET=""
  fi
  loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  case "$loc" in
    *[Uu][Tt][Ff]-8* | *[Uu][Tt][Ff]8*) RULE_CH='━' SEP='·' ;;
    *) RULE_CH='=' SEP='-' ;;
  esac
  # The pane's shell doesn't export COLUMNS, so ask the terminal first. A size of 0 (a
  # pty whose size was never set) counts as unknown.
  [ -t 1 ] && w="$(stty size 2>/dev/null </dev/tty | awk '{ print $2 }')"
  case "$w" in '' | *[!0-9]* | 0) w="${COLUMNS:-}" ;; esac
  case "$w" in '' | *[!0-9]* | 0) w=80 ;; esac
  [ "${#w}" -le 4 ] || w=200
  [ "$w" -lt 40 ] && w=40
  [ "$w" -gt 200 ] && w=200
  WIDTH="$w"
}

# The program ID Rex shows as the review pane's chip (OSC 7501 app=): the reviewer CLI's
# name, or claude-code for Claude, the ID Claude Code itself reports. Empty for a name
# outside the protocol's [A-Za-z0-9_.+-]{1,32}.
reviewer_app() { # REVIEWER-NAME
  local rest n
  [ "$1" = claude ] && {
    printf 'claude-code'
    return 0
  }
  # In the C locale, so a letter like é is never in A-Z, whatever the user's locale.
  rest="$(printf '%s:' "$1" | LC_ALL=C tr -d 'A-Za-z0-9_.+-')"
  n="$(printf '%s' "$1" | LC_ALL=C wc -c | tr -d ' ')"
  [ "$rest" = : ] && [ "$n" -ge 1 ] && [ "$n" -le 32 ] && printf '%s' "$1"
  return 0
}

# Tell Rex the review pane's state (working, done or error), which its chrome shows, on the
# rex-pair record, with the reviewer's app ID. A round's start also rewrites the pane's root
# record as idle with that app, so the chip names the reviewer that runs now (a fallback
# starts a new run with another reviewer in the same pane). Only literals and the checked
# app ID go into the sequence.
program_status() { # working|done|error
  [ "${PSTATUS:-0}" = 1 ] || return 0
  local app pairs=""
  app="$(reviewer_app "${REVIEWER_NAME:-}")"
  [ -n "$app" ] && pairs=":app=$app"
  case "$1" in working | "done" | error) ;; *) return 0 ;; esac
  # shellcheck disable=SC1003 # the strings end in a backslash: ST is ESC then a backslash
  if [ "$1" = working ] && [ -n "$app" ]; then printf '\033]7501;state=idle:app=%s\033\\' "$app"; fi
  # shellcheck disable=SC1003
  printf '\033]7501;id=rex-pair%s:state=%s\033\\' "$pairs" "$1"
  return 0
}

# Text from a file or a reviewer, without control characters (bytes 0-31 and 127). In the
# C locale tr never fails on invalid UTF-8, and UTF-8 text passes through unchanged.
clean_text() { printf '%s' "$1" | LC_ALL=C tr -d '[:cntrl:]'; }

# The jq program for the live view: the adapter's filter, with every control character
# except newline and tab removed from what it prints. Printed with %s: in a printf format
# string, newer bash would turn the \u escapes into real characters.
view_program() { # FILTER
  printf '%s' "($1)"
  printf '%s' ' | tostring | gsub("[\u0000-\u0008\u000b-\u001f\u007f]"; "")'
}

# A finding's headline line: a top-level line that starts with a severity followed by a
# separator, optionally after a heading mark, bold and a list marker. The dashes are
# alternatives in a group, not in a bracket: under LC_ALL=C a bracket would match any one
# of their bytes. "Low 1:" (a digit after the severity) is not matched on purpose: it looks
# like a round-2 "earlier finding" line ("- **Medium 1 - resolved**").
FINDING_RE='^(#+[[:space:]]+)?(\*\*)?(([0-9]+[.)]|[-*])[[:space:]]+)?(\*\*)?(high|medium|low)([[:space:]]*(:|/|\)|\]|\*|,|\(|—|–)|[[:space:]]+-[[:space:]])'

# How many findings a review lists (see FINDING_RE). A best-effort hint for the banner; the
# review file is the record.
count_findings() { # REVIEW.md
  [ -f "$1" ] || {
    printf '0'
    return 0
  }
  LC_ALL=C grep -aEic "$FINDING_RE" "$1" || true
}

# The lines count_findings counts, as they are (untrusted text: the caller cleans them).
# -a in both: a NUL byte must not turn the lines into grep's "Binary file ... matches".
finding_headlines() { # REVIEW.md
  [ -f "$1" ] || return 0
  LC_ALL=C grep -aEi "$FINDING_RE" "$1" || true
}

fmt_secs() { # SECONDS
  local s="${1:-0}"
  case "$s" in '' | *[!0-9]*) s=0 ;; esac
  if [ "$s" -lt 60 ]; then
    printf '%ss' "$s"
  elif [ "$s" -lt 3600 ]; then
    printf '%dm%02ds' $((s / 60)) $((s % 60))
  else
    printf '%dh%02dm' $((s / 3600)) $((s % 3600 / 60))
  fi
}

# "━━━ TEXT ━━━…", one column narrower than the terminal so it never wraps. TEXT is built
# only from fixed words, numbers and reviewer names (a-z, 0-9 and -, as load_reviewer
# requires), so its length is its width.
rule_line() { # TEXT
  local line n
  line="$RULE_CH$RULE_CH$RULE_CH $1 "
  n=$((WIDTH - 1 - ${#line}))
  [ "$n" -ge 3 ] || n=3
  while [ "$n" -gt 0 ]; do
    line="$line$RULE_CH"
    n=$((n - 1))
  done
  printf '%s' "$line"
}

kind_word() { if [ "$1" = diff ]; then printf audit; else printf round; fi; }

print_header() { # KIND N RUN REVIEWER PLAN-NAME [BASE]
  printf '\n%s%s%s\n' "$C_HEAD" "$(rule_line "rex-pair $SEP $(kind_word "$1") $2 $SEP $(clean_text "$4")")" "$C_RESET"
  printf '    plan    %s\n' "$(clean_text "$5")"
  printf '    run     %s    started %s\n' "$(clean_text "$3")" "$(date +%H:%M:%S)"
  [ -n "${6:-}" ] && printf '    base    %s\n' "$(clean_text "$6" | cut -c 1-12)"
  return 0
}

# The outcome as a word: SHIP, HOLD, FAILED, TIMEOUT, INVALID, ABANDONED, and for a round
# that didn't finish ok but printed a verdict, e.g. "FAILED (said SHIP)". The banner and the
# notification both use it, so they can't disagree.
outcome_label() { # OUTCOME VERDICT
  local label
  if [ "$1" = ok ] && { [ "$2" = SHIP ] || [ "$2" = HOLD ]; }; then
    printf '%s' "$2"
    return 0
  fi
  case "$1" in
    timeout) label=TIMEOUT ;;
    invalid) label=INVALID ;;
    abandoned) label=ABANDONED ;;
    *) label=FAILED ;;
  esac
  case "$2" in SHIP | HOLD) label="$label (said $2)" ;; esac
  printf '%s' "$label"
}

# " - 3 findings" style suffix for a HOLD, or nothing (never "0 findings").
findings_suffix() { # SEPARATOR REVIEW-PATH
  local k
  k="$(count_findings "$2")"
  case "$k" in '' | 0 | *[!0-9]*) ;; 1) printf ' %s 1 finding' "$1" ;; *) printf ' %s %s findings' "$1" "$k" ;; esac
}

print_banner() { # OUTCOME VERDICT KIND N SECS ERROR REVIEW-PATH [REVIEWER]
  local label color text err
  label="$(outcome_label "$1" "$2")"
  text="$label $SEP $(kind_word "$3") $4"
  [ -n "${8:-}" ] && text="$text $SEP $(clean_text "$8")"
  case "$label" in
    SHIP) color="$C_SHIP" ;;
    HOLD)
      color="$C_HOLD"
      text="$text$(findings_suffix "$SEP" "$7")"
      ;;
    *) color="$C_BAD" ;;
  esac
  text="$text $SEP $(fmt_secs "$5")"
  printf '\n%s%s%s\n' "$color" "$(rule_line "$text")" "$C_RESET"
  if [ "$label" != SHIP ] && [ "$label" != HOLD ]; then
    # The first non-empty line of the error, if there is one.
    err="$(printf '%s\n' "$6" | tr -d '\r' | awk 'NF { print; exit }' | head -c 200)"
    err="$(clean_text "$err")"
    [ -n "$err" ] && printf '    error   %s\n' "$err"
  fi
  [ -f "$7" ] && printf '    review  %s\n' "$7"
  return 0
}
