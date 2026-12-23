# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# Basics shared by every command: messages, time, hashing, atomic writes, quoting.

die() {
  # Without control characters (newline and tab kept): messages can hold a plan path.
  printf 'rex-pair: %s\n' "$(printf '%s' "$*" | LC_ALL=C tr -d '\000-\010\013-\037\177')" >&2
  # While a review command is starting, tell `wait` why it failed (wait.sh).
  if declare -F record_attempt_failure >/dev/null; then record_attempt_failure "$*"; fi
  exit 2
}
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

sha_stdin() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | cut -d' ' -f1
  else
    sha256sum | cut -d' ' -f1
  fi
}
sha_file() { sha_stdin <"$1"; }

# Write stdin to $1 all at once: a reader sees the old file or the new one, never half.
publish() {
  local tmp="$1.tmp.$$"
  cat >"$tmp" && mv -f "$tmp" "$1"
}

need_basics() {
  command -v jq >/dev/null 2>&1 || die "jq is needed (brew install jq, or apt install jq)."
  command -v shasum >/dev/null 2>&1 || command -v sha256sum >/dev/null 2>&1 ||
    die "shasum or sha256sum is needed."
}

# Quote $1 as a single POSIX shell word: 'it'\''s'. Safe to paste into any sh command line.
sh_quote() {
  local s="$1" out="" rest
  while :; do
    case "$s" in
      *\'*)
        rest="${s#*\'}"
        out="$out${s%%\'*}'\\''"
        s="$rest"
        ;;
      *)
        out="$out$s"
        break
        ;;
    esac
  done
  printf "'%s'" "$out"
}

# Replace every literal occurrence of $2 in $1 with $3. Plain bash `${s//pat/rep}` treats
# `&` in the replacement differently in bash 3.2 and 5.2, so it isn't used for templates.
replace_all() {
  local s="$1" pat="$2" rep="$3" out=""
  while :; do
    case "$s" in
      *"$pat"*)
        out="$out${s%%"$pat"*}$rep"
        s="${s#*"$pat"}"
        ;;
      *)
        printf '%s' "$out$s"
        return 0
        ;;
    esac
  done
}

# Deterministic test hook: when REX_PAIR_TEST_PAUSE names this point, announce arrival
# ($REX_PAIR_TEST_PAUSE_DIR/NAME.reached) and wait (60 s cap) for NAME.go. No-op otherwise.
test_pause() {
  [ "${REX_PAIR_TEST_PAUSE:-}" = "$1" ] || return 0
  local d="${REX_PAIR_TEST_PAUSE_DIR:-}" i=0
  [ -n "$d" ] || return 0
  : >"$d/$1.reached"
  while [ ! -e "$d/$1.go" ] && [ "$i" -lt 600 ]; do
    sleep 0.1
    i=$((i + 1))
  done
}

# Check a reviewer's model or effort setting before it goes into argv. Empty means unset.
# A model can't start with "-", so it can never be read as a flag.
reviewer_opt_check() { # VAR VALUE model|effort [ALLOWED-EFFORTS...]
  local var="$1" v="$2" kind="$3" ok=""
  shift 3
  [ -n "$v" ] || return 0
  if [ "$kind" = model ]; then
    case "$v" in *"
"*) die "$var must be a model name on one line." ;; esac
    printf '%s' "$v" | LC_ALL=C grep -Eqx '[A-Za-z0-9][A-Za-z0-9._:/-]{0,79}' ||
      die "$var must be a model name (letters, digits, . _ : / -; up to 80, not starting with -): $v"
    return 0
  fi
  for ok in "$@"; do [ "$v" = "$ok" ] && return 0; done
  die "$var must be one of: $*. Got: $v"
}

# Run a command for at most SECONDS, with no input; prints its output and returns its exit
# code, or 124 when time ran out. It runs in its own process group, killed whole when time
# runs out, and writes to temp files, so nothing it leaves behind can hold a pipe open.
run_limited() ( # SECONDS COMMAND...
  limit="$1" i=0
  shift
  tmp="$(mktemp "${TMPDIR:-/tmp}/rex-pair-run.XXXXXX")" || exit 1
  trap 'rm -f "$tmp" "$tmp.err"' EXIT
  set -m
  "$@" </dev/null >"$tmp" 2>"$tmp.err" &
  pid=$!
  set +m
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$i" -ge $((limit * 10)) ]; then
      kill -TERM -- "-$pid" 2>/dev/null
      sleep 0.2
      kill -KILL -- "-$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      exit 124
    fi
    sleep 0.1
    i=$((i + 1))
  done
  wait "$pid"
  code=$?
  cat "$tmp"
  cat "$tmp.err" >&2
  exit "$code"
)
