# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# Processes and the per-plan lock.
#
# Process identity: a pid alone isn't enough, because lock and status files outlive
# crashes and reboots while pids get reused. Everything recorded here is an ID,
# "PID@START" (START = the process's start time from ps), and a process only counts as
# alive, or gets signalled, if its pid is running *and* its start time still matches.
#
# Lock protocol (one review pane per plan, so contention only comes from mistakes and
# crashes):
#   - acquire: `ln -s "$MY_ID" lock`. Atomic, and the link names its owner from the
#     first instant, so there's no window where a lock exists without an owner.
#   - release: only by its owner (the link must still name MY_ID).
#   - never reclaimed automatically. A lock whose owner is gone fails closed, and only
#     `rex-pair stop` (an operator action) removes it. stop re-reads the link right
#     before removing it; two stops racing each other could still interleave in that
#     instant, since shell has no atomic compare-and-delete, so don't run two at once.

# A process's start time in a form that doesn't depend on who asks: on Linux the start
# tick since boot from /proc (field 22, read after the last ')' since the command name
# may contain spaces), elsewhere ps's start time in the C locale and UTC. Empty if the
# process is gone or unreadable.
proc_start() {
  local f="/proc/$1/stat" t
  if [ -r "$f" ]; then
    t="$(sed 's/.*) //' "$f" 2>/dev/null | cut -d' ' -f20)"
    [ -n "$t" ] && printf 'tick:%s' "$t"
    return 0
  fi
  LC_ALL=C TZ=UTC0 ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//'
}
proc_id() { printf '%s@%s' "$1" "$(proc_start "$1")"; }

# Seconds since the epoch when the machine booted, or empty if unknown.
boot_time() {
  if [ -r /proc/stat ]; then
    awk '$1 == "btime" { print $2 }' /proc/stat
  else
    sysctl -n kern.boottime 2>/dev/null | parse_boottime
  fi
}
# macOS `sysctl -n kern.boottime`: "{ sec = 1795442358, usec = 972754 } Mon Nov 23 ...".
# Anchored on the leading "{ sec = ", so the "sec = " inside "usec = " can't match.
parse_boottime() { sed -n 's/^{ sec = \([0-9][0-9]*\),.*/\1/p'; }
file_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

MY_ID=""
my_id() {
  [ -n "$MY_ID" ] || MY_ID="$(proc_id $$)"
  printf '%s' "$MY_ID"
}

# Is the process with ID $1 (PID@START, or a bare PID) still that process? If the pid is
# running but either start time is unknown (not readable now, or not recorded then), it
# counts as alive: when unsure, fail closed.
id_alive() {
  local id="${1:-}" pid now recorded
  pid="${id%%@*}"
  case "$pid" in '' | *[!0-9]*) return 1 ;; esac
  kill -0 "$pid" 2>/dev/null || return 1
  case "$id" in *@*) ;; *) return 0 ;; esac
  recorded="${id#*@}"
  now="$(proc_start "$pid")"
  [ -z "$now" ] || [ -z "$recorded" ] || [ "$now" = "$recorded" ]
}

# Is process group $1 still ours? A pid isn't reused while a group with that ID exists,
# so: the group exists, and its leader is either gone or still the recorded leader ($2,
# its start time). If the leader is running with another start time, the ID was reused.
group_alive() {
  local g="${1:-}" start="${2:-}" now
  case "$g" in '' | null | *[!0-9]*) return 1 ;; esac
  kill -0 -- "-$g" 2>/dev/null || return 1
  [ -n "$start" ] || return 0
  kill -0 "$g" 2>/dev/null || return 0
  now="$(proc_start "$g")"
  [ -z "$now" ] || [ "$now" = "$start" ]
}

# Is the reviewer group of round prefix $1 still ours? As group_alive, and additionally:
# a round launched before the last boot can't have a live group (everything died at
# reboot), so a group with that ID now belongs to something else and is never signalled.
round_group_alive() {
  local pre="$1" launched boot
  launched="$(file_mtime "$pre.launched")"
  boot="$(boot_time)"
  if [ -n "$launched" ] && [ -n "$boot" ] && [ "$launched" -lt "$boot" ]; then
    return 1
  fi
  group_alive "$(round_pgid "$pre")" "$(round_pgid_start "$pre")"
}

# End round prefix $1's reviewer group, if it is still ours.
stop_round_group() {
  round_group_alive "$1" || return 0
  stop_group "$(round_pgid "$1")" "$(round_pgid_start "$1")"
}

# The process group of round file prefix $1 (from its status, else its launched file).
round_pgid() {
  local g
  g="$(jq -r '.pgid // empty' "$1.status.json" 2>/dev/null)"
  [ -z "$g" ] && [ -f "$1.launched" ] && g="$(head -n 1 "$1.launched")"
  printf '%s' "$g"
}
round_pgid_start() { jq -r '.pgid_start // empty' "$1.status.json" 2>/dev/null; }

# A round's runner, as an ID (status files from before IDs: the bare pid).
round_runner_id() { jq -r '.runner_id // .runner_pid // empty' "$1.status.json" 2>/dev/null; }

stop_group() { # PGID [LEADER-START]
  group_alive "$1" "${2:-}" || return 0
  kill -TERM -- "-$1" 2>/dev/null
  local i=0
  while group_alive "$1" "${2:-}" && [ "$i" -lt 50 ]; do
    sleep 0.2
    i=$((i + 1))
  done
  kill -KILL -- "-$1" 2>/dev/null
  return 0
}

# The viewer and the time-limit watcher each run as their own process group,
# so ending one ends its children too (tail, jq, sleep).
end_helper() {
  [ -n "${1:-}" ] && kill -TERM -- "-$1" 2>/dev/null
  return 0
}

# ---- Scratch folders (see round.sh make_scratch) ------------------------------------------
#
# $PRE.scratch records {dir, parent}. A folder is removed only if it is exactly what
# rex-pair made: an absolute path, named rex-pair-scratch.XXXXXX (6 letters or digits),
# with no .. in it, a real folder (not a symlink), whose parent's real path is the
# recorded one. The record goes only once the folder is gone, so `stop` can retry.

scratch_ok() { # DIR PARENT
  local d="$1" p="$2" base suf real
  [ -n "$d" ] && [ -n "$p" ] || return 1
  case "$d" in /*) ;; *) return 1 ;; esac
  case "/$d/" in */../*) return 1 ;; esac
  base="${d##*/}"
  case "$base" in rex-pair-scratch.*) ;; *) return 1 ;; esac
  suf="${base#rex-pair-scratch.}"
  [ "${#suf}" = 6 ] || return 1
  case "$suf" in *[!A-Za-z0-9]*) return 1 ;; esac
  [ -d "$d" ] && [ ! -L "$d" ] || return 1
  real="$(cd -P "$(dirname "$d")" 2>/dev/null && pwd -P)" || return 1
  [ "$real" = "$p" ]
}

scratch_rm() { # PRE: 0 when the folder is gone (or there was none), 1 when it is left
  local rec="$1.scratch" d p
  [ -f "$rec" ] || return 0
  d="$(jq -r '.dir // empty' "$rec" 2>/dev/null)"
  p="$(jq -r '.parent // empty' "$rec" 2>/dev/null)"
  if scratch_ok "$d" "$p"; then
    rm -rf "$d" 2>/dev/null || {
      chmod -R u+w "$d" 2>/dev/null
      rm -rf "$d" 2>/dev/null
    }
  fi
  if [ -n "$d" ] && [ ! -e "$d" ] && [ ! -L "$d" ]; then
    rm -f "$rec"
    return 0
  fi
  printf "rex-pair: could not remove the reviewer's scratch folder %s; rex-pair stop retries.\n" "${d:-(unreadable record $rec)}" >&2
  return 1
}

# Retry the scratch records of every review of this plan, skipping rounds that may still
# be active (status running with a live runner or reviewer, or unreadable).
scratch_retry_all() {
  local rec pre outcome
  for rec in "$PLANDIR"/runs/*/*.scratch; do
    [ -f "$rec" ] || continue
    pre="${rec%.scratch}"
    outcome="$(jq -r '.outcome // empty' "$pre.status.json" 2>/dev/null)"
    if [ -z "$outcome" ] ||
      { [ "$outcome" = running ] && { id_alive "$(round_runner_id "$pre")" || round_group_alive "$pre"; }; }; then
      printf 'rex-pair: %s may still be running; leaving its scratch folder.\n' "$pre" >&2
      continue
    fi
    scratch_rm "$pre" || true
  done
}

# Refuse while any round or audit of review dir $1 is still running; mark the ones whose
# runner and reviewer have both gone as abandoned.
recover() {
  local rd="$1" s pre id
  for s in "$rd"/round-*.status.json "$rd"/diff-*.status.json; do
    [ -f "$s" ] || continue
    [ "$(jq -r '.outcome' "$s" 2>/dev/null)" = running ] || continue
    pre="${s%.status.json}"
    id="$(round_runner_id "$pre")"
    if id_alive "$id"; then
      die "$(basename "$pre") is still running (pid ${id%%@*})."
    fi
    if round_group_alive "$pre"; then
      die "the reviewer from $(basename "$pre") is still running. End it with: $(cmd_for stop)"
    fi
    scratch_rm "$pre" || true
    jq --arg t "$(now)" '.outcome = "abandoned" | .finished_at = $t' "$s" | publish "$s"
  done
}

lock_owner() { readlink "$PLANDIR/lock" 2>/dev/null; }

LOCKED=""
take_lock() {
  mkdir -p "$PLANDIR" || die "cannot create $PLANDIR"
  if ln -s "$(my_id)" "$PLANDIR/lock" 2>/dev/null; then
    LOCKED=1
    test_pause lock-taken
    return 0
  fi
  local holder
  holder="$(lock_owner)"
  test_pause lock-busy
  if id_alive "$holder"; then
    # Not a failure to report to `wait` (wait.sh): its round may be the one being waited for.
    # shellcheck disable=SC2034
    ATTEMPT_FILE=""
    die "another rex-pair (pid ${holder%%@*}) is working on this plan."
  fi
  die "stale lock from a process that is gone (pid ${holder%%@*}). If no review of this plan is running, clear it with: $(cmd_for stop)"
}

drop_lock() {
  [ -n "$LOCKED" ] || return 0
  [ "$(lock_owner)" = "$(my_id)" ] && rm -f "$PLANDIR/lock"
  LOCKED=""
}
