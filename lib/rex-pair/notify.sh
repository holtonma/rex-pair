# shellcheck shell=bash
# Sourced by bin/rex-pair. An opt-in notification when a round or audit finishes
# (REX_PAIR_NOTIFY): a desktop notification, a terminal bell, or both. Plan names are data:
# they reach the notifier only as arguments, never inside a script or a command line.

# What REX_PAIR_NOTIFY asks for: none, desktop, bell or both. A value it doesn't know means
# none, with one line on stderr.
notify_mode() {
  case "${REX_PAIR_NOTIFY:-}" in
    '' | 0 | [Oo][Ff][Ff] | [Nn][Oo] | [Ff][Aa][Ll][Ss][Ee]) printf none ;;
    1 | [Oo][Nn] | [Yy][Ee][Ss] | [Tt][Rr][Uu][Ee]) printf both ;;
    [Dd][Ee][Ss][Kk][Tt][Oo][Pp]) printf desktop ;;
    [Bb][Ee][Ll][Ll]) printf bell ;;
    *)
      printf 'rex-pair: REX_PAIR_NOTIFY must be on, off, desktop or bell; no notification sent.\n' >&2
      printf none
      ;;
  esac
}

# Run a notifier command in its own process group, with no input, no output and no stray
# file descriptors, and wait for it at most REX_PAIR_TEST_NOTIFY_WAIT tenths of a second
# (default 5 s). After that, end the whole group (TERM, then KILL), so a hung notifier, or a wrapper's
# children, can't hold the pane.
notify_run() { # COMMAND ARG...
  local pid i=0 limit="${REX_PAIR_TEST_NOTIFY_WAIT:-50}"
  case "$limit" in '' | *[!0-9]*) limit=50 ;; esac
  set -m
  "$@" </dev/null >/dev/null 2>&1 3>&- &
  pid=$!
  set +m
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt "$limit" ]; do
    sleep 0.1
    i=$((i + 1))
  done
  kill -TERM -- "-$pid" 2>/dev/null
  # One that ignores TERM gets about a second more, then KILL, so wait can't block.
  i=0
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 10 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  kill -KILL -- "-$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  return 0
}

# A desktop notification: osascript on macOS, notify-send elsewhere, or REX_PAIR_NOTIFY_BIN.
# The AppleScript is a fixed literal and the text comes in as argv items; the first argument
# after the script is the fixed title, so a plan name can't be read as an option.
notify_desktop() { # TITLE MESSAGE PLAN-NAME
  local os bin
  os="${REX_PAIR_TEST_OS:-$(uname -s 2>/dev/null)}"
  if [ "$os" = Darwin ]; then bin="${REX_PAIR_NOTIFY_BIN:-osascript}"; else bin="${REX_PAIR_NOTIFY_BIN:-notify-send}"; fi
  if ! command -v "$bin" >/dev/null 2>&1; then
    printf 'rex-pair: no desktop notifier (osascript or notify-send) found; set REX_PAIR_NOTIFY=bell for a terminal bell.\n' >&2
    return 0
  fi
  if [ "$os" = Darwin ]; then
    notify_run "$bin" -e 'on run argv' \
      -e 'display notification (item 2 of argv) with title (item 1 of argv) subtitle (item 3 of argv)' \
      -e 'end run' "$1" "$2" "$3"
  else
    notify_run "$bin" -- "$1" "$2 - $3"
  fi
}

# The one entry point, called once a round's status is final and its banner is printed.
notify_round() { # OUTCOME VERDICT KIND N PLAN-NAME REVIEW-PATH
  local mode label msg k
  mode="$(notify_mode)"
  [ "$mode" = none ] && return 0
  label="$(outcome_label "$1" "$2")"
  msg="$(kind_word "$3") $4 $label"
  if [ "$label" = HOLD ]; then
    k="$(count_findings "$6")"
    case "$k" in '' | 0 | *[!0-9]*) ;; 1) msg="$msg (1 finding)" ;; *) msg="$msg ($k findings)" ;; esac
  fi
  case "$mode" in both | desktop) notify_desktop rex-pair "$msg" "$(clean_text "$5")" ;; esac
  case "$mode" in both | bell) printf '\a' ;; esac
  return 0
}
