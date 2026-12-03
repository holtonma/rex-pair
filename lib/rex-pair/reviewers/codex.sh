# shellcheck shell=bash
# Reviewer adapter: OpenAI Codex CLI.
#
# Read-only: Codex's OS sandbox (`-s read-only`, and `sandbox_mode="read-only"` on resume).
# The sandbox can read the whole machine, so the frozen plan outside the repo needs no
# extra grant. Codex writes its final message to the -o file itself.
#
# Adapter contract (every reviewer file defines these; bash 3.2, so results go in
# globals rather than namerefs):
#   REVIEWER_NAME, REVIEWER_READONLY (sandbox | policy)
#   reviewer_check                          die unless the CLI is usable
#   reviewer_argv_new OUT REPO REVIEW_DIR   set REVIEWER_ARGV for a new session
#   reviewer_argv_resume SESSION OUT REPO REVIEW_DIR
#   reviewer_session_id EVENTS              print the session ID, or nothing
#   reviewer_final_message EVENTS OUT       write the final answer to OUT if the CLI didn't
#   reviewer_error EVENTS                   print the reviewer's own error message, if any
#                                           (usage limits and the like often go to EVENTS,
#                                           not stderr)
#   reviewer_view_filter                    print a jq program that renders EVENTS lines
#   reviewer_prompt_note                    one sentence for the prompt: what the reviewer's
#                                           tools can and can't do
# The prompt always arrives on stdin.

# shellcheck disable=SC2034 # read by round.sh and doctor
REVIEWER_NAME=codex
# shellcheck disable=SC2034
REVIEWER_READONLY=sandbox

reviewer_bin() { printf '%s' "${REX_PAIR_CODEX_BIN:-codex}"; }

reviewer_check() {
  local bin h r
  bin="$(reviewer_bin)"
  command -v "$bin" >/dev/null 2>&1 || die "codex is not on PATH (or set REX_PAIR_CODEX_BIN)."
  h="$("$bin" exec --help 2>&1)"
  r="$("$bin" exec resume --help 2>&1)"
  case "$h" in *--json*) ;; *) die "this codex has no 'exec --json'; update Codex." ;; esac
  case "$h" in *--output-last-message*) ;; *) die "this codex has no 'exec -o'; update Codex." ;; esac
  case "$r" in *--output-last-message*) ;; *) die "this codex has no 'exec resume -o'; update Codex." ;; esac
}

reviewer_argv_new() { # OUT REPO REVIEW_DIR
  REVIEWER_ARGV=("$(reviewer_bin)" exec --json -s read-only -C "$2" -o "$1" -)
}

reviewer_argv_resume() { # SESSION OUT REPO REVIEW_DIR
  REVIEWER_ARGV=("$(reviewer_bin)" exec resume "$1" --json -c 'sandbox_mode="read-only"' -o "$2" -)
}

reviewer_session_id() {
  jq -r 'select(.type == "thread.started") | .thread_id' "$1" 2>/dev/null | head -n 1
}

reviewer_final_message() { :; } # Codex writes -o itself

reviewer_error() {
  jq -c 'select(.type == "error" or .type == "turn.failed")' "$1" 2>/dev/null | tail -n 1 |
    jq -r '.message // .error.message // empty' 2>/dev/null
}

reviewer_prompt_note() {
  printf '%s' "you run in a read-only sandbox: read any file and run read-only commands, such as the tests, but write nothing."
}

reviewer_view_filter() {
  cat <<'JQ'
if .type == "thread.started" then "codex session " + .thread_id
elif .type == "item.completed" then
  (.item | if .type == "agent_message" then .text
           else "[" + .type + "] " + ((.command // .text // "") | tostring | .[0:160]) end)
else empty end
JQ
}
