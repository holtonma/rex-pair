# shellcheck shell=bash
# Reviewer adapter: Gemini CLI, headless (`gemini -p ... -o stream-json`). EXPERIMENTAL.
#
# Read-only is enforced by Gemini CLI's policy engine, not the OS. The setup was checked
# against the Gemini CLI 0.72 source, not yet by a live run, so it is refused unless
# REX_PAIR_ALLOW_UNSANDBOXED=1. Four layers:
#   --admin-policy gemini-policy.toml   Admin-tier rules: deny every tool except read_file,
#                                       read_many_files, list_directory, glob, grep_search.
#                                       They beat user policies, --allowed-tools and YOLO.
#   GEMINI_CLI_HOME=RUN/gemini-home     a clean home owned by rex-pair: none of your Gemini
#                                       hooks, extensions, policies, MCP servers or OAuth
#                                       login. Auth comes from the environment.
#   GEMINI_RESTRICTED_MODE=true         the repo is untrusted: its .gemini/settings.json,
#     (+ folderTrust disabled, so       hooks, MCP servers and .env don't load. Never
#      headless doesn't exit 55)        --skip-trust.
#   --approval-mode default, -e none,   no plan mode (its prompt says to write a plan file),
#   --allowed-mcp-server-names <none>   no extensions, no MCP servers.
# NO_BROWSER=1 makes a missing login fail fast; otherwise Gemini asks "[Y/n]" on stdout
# and reads the answer from stdin, which is the prompt.
# Every `env -u` comes before every assignment: macOS env reads a later -u as the command.
# Contract: see reviewers/codex.sh.

# shellcheck disable=SC2034 # read by round.sh and doctor
REVIEWER_NAME=gemini
# shellcheck disable=SC2034
REVIEWER_READONLY=policy

GEMINI_NO_MCP=rex-pair-none # an MCP server name that matches nothing, so none connect

reviewer_bin() { printf '%s' "${REX_PAIR_GEMINI_BIN:-gemini}"; }

gemini_policy_file() { printf '%s' "$SHARE_DIR/gemini-policy.toml"; }

# Where Gemini looks for system admin policies (fixed paths in Gemini CLI). If any .toml is
# there, Gemini ignores --admin-policy with only a warning.
gemini_system_policy_dir() {
  if [ -n "${REX_PAIR_TEST_GEMINI_SYSDIR:-}" ]; then
    printf '%s' "$REX_PAIR_TEST_GEMINI_SYSDIR"
  elif [ "$(uname -s)" = Darwin ]; then
    printf '%s' "/Library/Application Support/GeminiCli/policies"
  else
    printf '%s' "/etc/gemini-cli/policies"
  fi
}

# The auth mode, in Gemini's own terms: vertex-ai, gemini-api-key, or nothing. Mirrors
# what Gemini 0.72 accepts (getAuthTypeFromEnv, validateAuthMethod).
gemini_auth_mode() {
  if [ "${GOOGLE_GENAI_USE_VERTEXAI:-}" = true ] &&
    { [ -n "${GOOGLE_API_KEY:-}" ] ||
      { [ -n "${GOOGLE_CLOUD_PROJECT:-}" ] && [ -n "${GOOGLE_CLOUD_LOCATION:-}" ]; }; }; then
    printf vertex-ai
  elif [ -n "${GEMINI_API_KEY:-}" ]; then
    printf gemini-api-key
  fi
}

reviewer_check() {
  local bin h flag dir f
  [ "${REX_PAIR_ALLOW_UNSANDBOXED:-}" = 1 ] ||
    die "the gemini reviewer is experimental: its read-only setup is verified against Gemini CLI's source, not a live run yet. Set REX_PAIR_ALLOW_UNSANDBOXED=1 to use it."
  bin="$(reviewer_bin)"
  command -v "$bin" >/dev/null 2>&1 || die "gemini is not on PATH (or set REX_PAIR_GEMINI_BIN)."
  h="$("$bin" --help 2>&1)"
  for flag in --admin-policy --approval-mode --include-directories --output-format --resume --extensions --allowed-mcp-server-names; do
    case "$h" in *"$flag"*) ;; *) die "this gemini has no '$flag'; update Gemini CLI (0.72 or later)." ;; esac
  done
  [ -f "$(gemini_policy_file)" ] || die "the gemini policy file is missing: $(gemini_policy_file). Reinstall rex-pair."
  # Like Gemini: any entry whose name ends in .toml counts (hidden names, dangling links and
  # directories too), so `find -name`, not a glob. -H follows the dir itself if it is a
  # symlink, as Gemini's readdir does.
  dir="$(gemini_system_policy_dir)"
  f="$(find -H "$dir" -mindepth 1 -maxdepth 1 -name '*.toml' 2>/dev/null | head -n 1)"
  [ -z "$f" ] ||
    die "Gemini would ignore rex-pair's read-only policy because $dir has system policies. Use another reviewer."
  [ -n "$(gemini_auth_mode)" ] ||
    die "set GEMINI_API_KEY (Google sign-in no longer works for Gemini CLI), or configure Vertex AI (GOOGLE_GENAI_USE_VERTEXAI=true with GOOGLE_API_KEY, or GOOGLE_CLOUD_PROJECT and GOOGLE_CLOUD_LOCATION)."
  return 0
}

# Write the clean Gemini home's settings. Settings beat env for the auth type.
gemini_write_home() { # HOME-DIR AUTH-MODE
  mkdir -p "$1/.gemini" || die "cannot create $1/.gemini"
  jq -n --arg auth "$2" --arg none "$GEMINI_NO_MCP" '{
      security: {folderTrust: {enabled: false}, auth: {selectedType: $auth}},
      hooksConfig: {enabled: false},
      skills: {enabled: false},
      general: {checkpointing: {enabled: false}},
      mcp: {allowed: [$none]}
    }' | publish "$1/.gemini/settings.json"
}

gemini_argv() { # REVIEW_DIR [extra...]
  local dir="$1" home="$1/gemini-home" auth
  shift
  auth="$(gemini_auth_mode)"
  gemini_write_home "$home" "$auth"
  REVIEWER_ARGV=(env -u GEMINI_CLI_TRUST_WORKSPACE -u GEMINI_CLI_SYSTEM_SETTINGS_PATH
    -u GOOGLE_GENAI_USE_GCA -u GOOGLE_GEMINI_BASE_URL -u CLOUD_SHELL
    -u GEMINI_CLI_USE_COMPUTE_ADC -u GEMINI_CLI_AUTH_OVERRIDE)
  [ "$auth" = gemini-api-key ] && REVIEWER_ARGV+=(-u GOOGLE_GENAI_USE_VERTEXAI)
  REVIEWER_ARGV+=(NO_BROWSER=1 GEMINI_RESTRICTED_MODE=true "GEMINI_CLI_HOME=$home"
    "$(reviewer_bin)" --approval-mode default --admin-policy "$(gemini_policy_file)"
    -e none --allowed-mcp-server-names "$GEMINI_NO_MCP" -o stream-json
    --include-directories "$dir"
    -p "Follow the review instructions above.")
  [ -n "${REX_PAIR_GEMINI_MODEL:-}" ] && REVIEWER_ARGV+=(-m "$REX_PAIR_GEMINI_MODEL")
  [ $# -gt 0 ] && REVIEWER_ARGV+=("$@")
  return 0
}

reviewer_argv_new() { gemini_argv "$3"; }                  # OUT REPO REVIEW_DIR
reviewer_argv_resume() { gemini_argv "$4" --resume "$1"; } # SESSION OUT REPO REVIEW_DIR

# Events are read line by line and non-JSON lines skipped: stdout can carry plain text.
gemini_events() { # EVENTS JQ-PROGRAM (run over the array of events)
  jq -n -R -r "[inputs | fromjson? | select(type == \"object\")] as \$e | \$e | $2" "$1" 2>/dev/null
}

reviewer_session_id() {
  gemini_events "$1" 'map(select(.type == "init") | .session_id // empty) | last // empty'
}

# Only after a successful result: the assistant's text after its last tool call. Without
# one, nothing is written, so the round can't end ok.
reviewer_final_message() { # EVENTS OUT
  local text
  # shellcheck disable=SC2016 # $r and $t are jq variables
  text="$(gemini_events "$1" '
    (map(select(.type == "result")) | last) as $r
    | if ($r.status // "") != "success" then empty else
        ([to_entries[] | select(.value.type == "tool_use" or .value.type == "tool_result") | .key] | max // -1) as $t
        | [to_entries[] | select(.key > $t and .value.type == "message" and .value.role == "assistant")
            | .value.content | tostring] | join("")
      end')"
  [ -n "$text" ] || return 0
  printf '%s\n' "$text" >"$2"
}

reviewer_error() {
  # shellcheck disable=SC2016 # $r is a jq variable
  gemini_events "$1" '
    (map(select(.type == "result")) | last) as $r
    | if $r != null then
        (if $r.status == "error" then ($r.error.message // "gemini ended with an error (no message)") else empty end)
      else (map(select(.type == "error" and .severity == "error")) | last | .message // empty) end
    | tostring'
}

reviewer_prompt_note() {
  printf '%s' "you can read files (read_file, grep_search, glob) but cannot run commands, so you cannot run the tests; never claim a test result you did not see."
}

reviewer_view_filter() {
  cat <<'JQ'
if .type == "init" then "gemini session " + (.session_id // "" | tostring)
elif .type == "message" and .role == "assistant" then (.content // "" | tostring)
elif .type == "tool_use" then "[" + (.tool_name // "" | tostring) + "] " + ((.parameters.file_path // .parameters.pattern // .parameters.dir_path // .parameters.path // "") | tostring | .[0:160])
else empty end
JQ
}
