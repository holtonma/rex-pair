# shellcheck shell=bash
# Reviewer adapter: Claude Code, headless (`claude -p`).
#
# Read-only, enforced by Claude Code (policy, not an OS sandbox):
#   --tools Read,Grep,Glob      the only built-in tools it has: nothing can write or run code
#   --permission-mode dontAsk   anything not pre-approved is denied, never prompted for.
#                               (Not `plan`: its system prompt tells the model to write a
#                               plan file and end with ExitPlanMode, which fights the
#                               review rubric's "last line must be the verdict".)
#   --restricted                no Bash or other code-running tools, ignores user/project/local
#                               settings (so your hooks don't run in the reviewer), and confines
#                               file tools to the working directory plus --add-dir
#   --strict-mcp-config         no MCP servers
#   --add-dir REVIEW_DIR        read access to the frozen plan and patch outside the repo
# Unlike Codex, it can't run the tests; it reads and reasons. The session continues with
# --resume, which keeps its ID and context. The final answer is the `result` event.
# Contract: see reviewers/codex.sh.

# shellcheck disable=SC2034 # read by round.sh and doctor
REVIEWER_NAME=claude
# shellcheck disable=SC2034
REVIEWER_READONLY=policy

# shellcheck disable=SC2034
REVIEWER_MODEL="${REX_PAIR_CLAUDE_MODEL:-}"
# shellcheck disable=SC2034
REVIEWER_EFFORT="${REX_PAIR_CLAUDE_EFFORT:-}"
REVIEWER_EFFORTS="low medium high xhigh max"

reviewer_bin() { printf '%s' "${REX_PAIR_CLAUDE_BIN:-claude}"; }

# `claude auth status` prints JSON; only a plain "loggedIn": false counts as signed out.
REVIEWER_LOGIN="claude auth login"
reviewer_signed_in() {
  ! run_limited 10 "$(reviewer_bin)" auth status 2>/dev/null |
    jq -e 'type == "object" and .loggedIn == false' >/dev/null 2>&1
}

reviewer_check() {
  local bin h flag flags="--print --restricted --tools --permission-mode --add-dir --output-format --resume --strict-mcp-config"
  reviewer_opt_check REX_PAIR_CLAUDE_MODEL "$REVIEWER_MODEL" model
  # shellcheck disable=SC2086 # the list is a fixed literal
  reviewer_opt_check REX_PAIR_CLAUDE_EFFORT "$REVIEWER_EFFORT" effort $REVIEWER_EFFORTS
  [ -n "$REVIEWER_MODEL" ] && flags="$flags --model"
  [ -n "$REVIEWER_EFFORT" ] && flags="$flags --effort"
  bin="$(reviewer_bin)"
  command -v "$bin" >/dev/null 2>&1 || die "claude is not on PATH (or set REX_PAIR_CLAUDE_BIN)."
  h="$("$bin" --help 2>&1)"
  for flag in $flags; do
    case "$h" in *"$flag"*) ;; *) die "this claude has no '$flag'; update Claude Code." ;; esac
  done
}

claude_argv() { # REVIEW_DIR [extra...]
  local dir="$1"
  shift
  REVIEWER_ARGV=("$(reviewer_bin)" -p --restricted --strict-mcp-config
    --permission-mode dontAsk --tools "Read,Grep,Glob" --add-dir "$dir"
    --output-format stream-json --verbose)
  [ -n "$REVIEWER_MODEL" ] && REVIEWER_ARGV+=(--model "$REVIEWER_MODEL")
  [ -n "$REVIEWER_EFFORT" ] && REVIEWER_ARGV+=(--effort "$REVIEWER_EFFORT")
  [ $# -gt 0 ] && REVIEWER_ARGV+=("$@")
  return 0
}

reviewer_argv_new() { claude_argv "$3"; }                  # OUT REPO REVIEW_DIR
reviewer_argv_resume() { claude_argv "$4" --resume "$1"; } # SESSION OUT REPO REVIEW_DIR

reviewer_session_id() {
  jq -r 'select(.type == "system" and .subtype == "init") | .session_id // empty' "$1" 2>/dev/null | tail -n 1
}

# The last event matching jq filter $2 in EVENTS $1, as one compact JSON line. (Selecting
# whole events before extracting text keeps multi-line answers intact.)
last_event() { jq -c "select($2)" "$1" 2>/dev/null | tail -n 1; }

reviewer_final_message() { # EVENTS OUT
  local ev
  ev="$(last_event "$1" '.type == "result" and (.is_error | not)')"
  [ -n "$ev" ] || return 0
  printf '%s' "$ev" | jq -r '.result // empty' >"$2"
}

reviewer_error() {
  local ev
  ev="$(last_event "$1" '.type == "result" and .is_error == true')"
  [ -n "$ev" ] || return 0
  printf '%s' "$ev" | jq -r '(.result // .error // .subtype // "error") | tostring'
}

reviewer_prompt_note() {
  printf '%s' "you can read files (Read, Grep, Glob) but cannot run commands, so you cannot run the tests; never claim a test result you did not see."
}

reviewer_view_filter() {
  cat <<'JQ'
if .type == "system" and .subtype == "init" then "claude session " + .session_id
elif .type == "assistant" then
  (.message.content[]? |
    if .type == "text" then .text
    elif .type == "tool_use" then "[" + .name + "] " + ((.input.file_path // .input.pattern // .input.path // "") | tostring | .[0:160])
    else empty end)
else empty end
JQ
}
