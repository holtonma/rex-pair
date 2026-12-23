# shellcheck shell=bash
# Reviewer adapter: OpenAI Codex CLI.
#
# Read-only, except one scratch folder: Codex's OS sandbox in workspace-write mode, with
# the scratch folder (made by round.sh, outside the plans folder, deleted after the round)
# as its only writable root, its working folder and its TMPDIR. So the reviewer can run
# the tests. The sandbox can read the whole machine, so the frozen plan outside the repo
# needs no extra grant. Codex writes its final message to the -o file itself.
#
# Checked live with codex-cli 0.172.0 (2026-12):
#   - only the scratch folder is writable: the repo, /tmp ($TMPDIR is excluded, then set to
#     the scratch folder) and the plans folder are denied. writable_roots is always given,
#     so a writable_roots in the user's ~/.codex/config.toml can't add folders.
#   - resume works from a new scratch folder (writable_roots names it; -C isn't accepted).
#   - `rex send` / `rex capture` are denied, so the reviewer can't drive Claude's pane.
#   - the sandbox blocks `ps` and `sysctl`, so tests that need them can't run there.
#   - macOS bash 3.2 makes here-document temp files outside TMPDIR, which works only
#     when the current folder is writable: tests have to run from the scratch folder.
# Because the working folder is the scratch folder, Codex doesn't pick up the repo's
# AGENTS.md from it; the prompt names the repo. Accepted gap: a test process that puts
# itself in its own process group can outlive the round's cleanup and write into the
# scratch folder after it was removed (the leftover is under the user's TMPDIR).
#
# Adapter contract (every reviewer file defines these; bash 3.2, so results go in
# globals rather than namerefs):
#   REVIEWER_NAME, REVIEWER_READONLY (sandbox | policy)
#   REVIEWER_MODEL, REVIEWER_EFFORT         set from the adapter's own variables when the
#                                           file is sourced (empty: the CLI's default), checked
#                                           by reviewer_check, used by reviewer_argv_*
#   REVIEWER_SCRATCH=yes                    optional: give the reviewer a scratch folder;
#                                           round.sh then sets SCRATCH (its real path)
#                                           before calling reviewer_argv_* and
#                                           reviewer_prompt_note, runs the reviewer there
#                                           with TMPDIR=SCRATCH, and removes it afterwards
#   reviewer_check                          die unless the CLI is usable
#   REVIEWER_LOGIN, reviewer_signed_in      optional: the command that signs in, and a quick
#                                           check that fails only when the CLI says plainly
#                                           that it isn't signed in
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
# shellcheck disable=SC2034
REVIEWER_SCRATCH=yes

# shellcheck disable=SC2034
REVIEWER_MODEL="${REX_PAIR_CODEX_MODEL:-}"
# shellcheck disable=SC2034
REVIEWER_EFFORT="${REX_PAIR_CODEX_EFFORT:-}"
# Codex 0.172 documents low, medium, high, xhigh and max for model_reasoning_effort, and
# says none and minimal aren't supported (checked in the 0.172.0 binary, 2026-12).
REVIEWER_EFFORTS="low medium high xhigh max"

reviewer_bin() { printf '%s' "${REX_PAIR_CODEX_BIN:-codex}"; }

# `codex login status` knows only Codex's own login, so it isn't asked when a key or another
# model provider may be in use.
REVIEWER_LOGIN="codex login"
reviewer_signed_in() {
  [ -z "${CODEX_API_KEY:-}${OPENAI_API_KEY:-}" ] || return 0
  ! grep -Eq '^[[:space:]]*(model_provider|profile)[[:space:]]*=' "${CODEX_HOME:-$HOME/.codex}/config.toml" 2>/dev/null || return 0
  case "$(run_limited 10 "$(reviewer_bin)" login status 2>&1)" in "Not logged in"*) return 1 ;; esac
  return 0
}

reviewer_check() {
  local bin h r
  # shellcheck disable=SC2086 # the list is a fixed literal
  reviewer_opt_check REX_PAIR_CODEX_MODEL "$REVIEWER_MODEL" model
  # shellcheck disable=SC2086
  reviewer_opt_check REX_PAIR_CODEX_EFFORT "$REVIEWER_EFFORT" effort $REVIEWER_EFFORTS
  bin="$(reviewer_bin)"
  command -v "$bin" >/dev/null 2>&1 || die "codex is not on PATH (or set REX_PAIR_CODEX_BIN)."
  h="$("$bin" exec --help 2>&1)"
  r="$("$bin" exec resume --help 2>&1)"
  case "$h" in *--json*) ;; *) die "this codex has no 'exec --json'; update Codex." ;; esac
  case "$h" in *--output-last-message*) ;; *) die "this codex has no 'exec -o'; update Codex." ;; esac
  case "$r" in *--output-last-message*) ;; *) die "this codex has no 'exec resume -o'; update Codex." ;; esac
  case "$h" in *--skip-git-repo-check*) ;; *) die "this codex has no 'exec --skip-git-repo-check'; update Codex." ;; esac
  if [ -n "$REVIEWER_MODEL" ]; then
    case "$h" in *--model*) ;; *) die "this codex has no 'exec --model'; update Codex." ;; esac
    case "$r" in *--model*) ;; *) die "this codex has no 'exec resume --model'; update Codex." ;; esac
  fi
  case "$r" in *--skip-git-repo-check*) ;; *) die "this codex has no 'exec resume --skip-git-repo-check'; update Codex." ;; esac
}

# The sandbox settings for both new and resumed sessions. writable_roots is a TOML array
# holding just the scratch folder (a JSON string is a valid TOML string).
codex_sandbox_config() {
  CODEX_CONFIG=(
    -c sandbox_workspace_write.exclude_tmpdir_env_var=true
    -c sandbox_workspace_write.exclude_slash_tmp=true
    -c sandbox_workspace_write.network_access=false
    -c "sandbox_workspace_write.writable_roots=$(jq -cn --arg s "$SCRATCH" '[$s]')"
  )
  # The model and effort, the same for new and resumed sessions. Effort is a TOML string.
  [ -n "$REVIEWER_MODEL" ] && CODEX_CONFIG+=(-m "$REVIEWER_MODEL")
  [ -n "$REVIEWER_EFFORT" ] && CODEX_CONFIG+=(-c "model_reasoning_effort=\"$REVIEWER_EFFORT\"")
  return 0
}

reviewer_argv_new() { # OUT REPO REVIEW_DIR
  codex_sandbox_config
  REVIEWER_ARGV=("$(reviewer_bin)" exec --json -s workspace-write --skip-git-repo-check -C "$SCRATCH"
    "${CODEX_CONFIG[@]}" -o "$1" -)
}

reviewer_argv_resume() { # SESSION OUT REPO REVIEW_DIR
  codex_sandbox_config
  REVIEWER_ARGV=("$(reviewer_bin)" exec resume "$1" --json --skip-git-repo-check
    -c 'sandbox_mode="workspace-write"' "${CODEX_CONFIG[@]}" -o "$2" -)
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
  printf 'you run in a sandbox: read any file; you may write only in your scratch folder %s, which is your current folder and your TMPDIR, and is deleted after this round. Run tests and other commands from there, using absolute paths into the repo; tools that change into the repo and write temp files there will fail. Some tests may skip because the sandbox blocks ps; that is expected. Edit nothing else.' "$SCRATCH"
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
