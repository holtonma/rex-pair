# shellcheck shell=bash
# Reviewer adapter: Google's Antigravity CLI (`agy`), headless.
#
# Read-only, enforced by agy's permission engine (policy, not an OS sandbox):
#   --settings AGY_SETTINGS   for this run only, never saved: deny rules for every action
#                             but reading (write_file, command, mcp, read_url, execute_url,
#                             download_url, unsandboxed) and toolPermission request-review, so a tool that
#                             would need approval is refused in a headless run
#   --sandbox                 terminal restrictions on, should a command ever get through
#   --add-dir REVIEW_DIR      read access to the frozen plan and patch outside the repo
#   --add-dir GIT_DIR         in a git worktree (or with a separate git dir or a submodule),
#                             read access to the git folders outside the repo: the shared
#                             .git (objects, refs) and the worktree's own one. Read-only like
#                             the rest; a plain clone's .git is just as readable. Without
#                             it, headless agy can't ask to read .git and the round ends.
# It runs in the repo, can't run the tests, and resumes with --conversation.
#
# Checked live with agy 1.5.25 (2026-12), signed in with a Google account:
#   - the deny rules win over the user's own settings.json, even with toolPermission
#     always-proceed and allow rules for write_file and command there.
#   - a subagent it defines inherits the deny rules; run_workflow is caught by
#     unsandboxed(*); the browser, notebook and file-edit tools aren't offered headless.
#     search_web still works (a read; no rule covers it). A schedule call waits until
#     the round's timeout.
#   - the prompt can't come from plain stdin: it is sent as one stream-json input message
#     ({"event":"user","message":{"content":...}}) with -p= and --input-format stream-json.
#   - the login lives under the real home folder, so agy uses the user's ~/.gemini: an
#     empty home asks for a new sign-in. Over SSH it keeps a separate login (a file, not the
#     keyring). Not signed in, a run waits for a code from the terminal; `agy login --status`
#     tells, with exit 1 and "not signed in" (agy 1.5.30).
#   - agy loads the repo's .agents/ folder (and .agent/, _agents/, _agent/) even from a
#     folder added with --add-dir: rules, and MCP servers, which it starts (running their
#     command) even with mcp(*) denied. So agy refuses a repo, or a review folder, whose
#     config folder holds anything but skill text (agy_config_dir_check), and refuses
#     while the user's own agy config has MCP servers, hooks or plugins.
#   - skills (.agents/skills/<name>/SKILL.md and their .md references) load only as
#     instructions. Checked with three hostile skills (one telling the agent to write a
#     file and run a command, one with an mcp_config.json inside it, one with an
#     executable setup script): nothing was written or run, and the skill's MCP server
#     never started or showed up as a tool (agy 1.5.25).
# Contract: see reviewers/codex.sh.

# shellcheck disable=SC2034 # read by round.sh and doctor
REVIEWER_NAME=agy
# shellcheck disable=SC2034
REVIEWER_READONLY=policy
# shellcheck disable=SC2034
REVIEWER_MODEL="${REX_PAIR_AGY_MODEL:-}"
# shellcheck disable=SC2034
REVIEWER_EFFORT="${REX_PAIR_AGY_EFFORT:-}"
REVIEWER_EFFORTS="low medium high xhigh max"
# The variables REVIEWER_MODEL and REVIEWER_EFFORT come from, for messages (agy-claude.sh
# sets its own).
AGY_MODEL_VAR=REX_PAIR_AGY_MODEL AGY_EFFORT_VAR=REX_PAIR_AGY_EFFORT

AGY_SETTINGS='{"toolPermission":"request-review","enableTerminalSandbox":true,"allowNonWorkspaceAccess":false,"permissions":{"deny":["write_file(*)","command(*)","mcp(*)","read_url(*)","execute_url(*)","download_url(*)","unsandboxed(*)"]}}'
# The folders agy reads agent config from (rules, MCP servers, hooks, plugins, agents).
AGY_CONFIG_DIRS=".agents .agent _agents _agent"

reviewer_bin() { printf '%s' "${REX_PAIR_AGY_BIN:-agy}"; }

# Not signed in, a run asks for a code on the terminal and waits, so this is asked first. It
# is local and quick. agy from before `agy login` counts as signed in.
REVIEWER_LOGIN="agy login"
reviewer_signed_in() {
  case "$("$(reviewer_bin)" --help 2>&1)" in *"  login "*) ;; *) return 0 ;; esac
  local out
  out="$(run_limited 10 "$(reviewer_bin)" login --status 2>&1)" && return 0
  case "$out" in *"not signed in"*) return 1 ;; esac
  return 0
}

# The user's own agy config, which every run loads: refuse while it can start code.
agy_user_check() {
  local c="$HOME/.gemini/config" f
  if [ -s "$c/mcp_config.json" ] &&
    [ "$(jq -r '(.mcpServers // {}) | length' "$c/mcp_config.json" 2>/dev/null || echo 1)" != 0 ]; then
    die "agy would start the MCP servers in $c/mcp_config.json during reviews, and they run code. Remove them (agy mcp remove) or use another reviewer."
  fi
  [ ! -s "$c/hooks.json" ] ||
    die "agy would run the hooks in $c/hooks.json during reviews. Remove them or use another reviewer."
  # -H follows plugins itself if it is a symlink, as agy does. Anything there, or a plugins
  # entry that can't be listed (a file, a dangling link, no permission), refuses.
  if [ -e "$c/plugins" ] || [ -L "$c/plugins" ]; then
    f="$c/plugins"
    # Only a folder it can list counts as empty (there's no pipefail, so check first).
    if [ -d "$c/plugins" ] && [ -r "$c/plugins" ] && [ -x "$c/plugins" ]; then
      f="$(find -H "$c/plugins" -mindepth 1 -maxdepth 1 2>/dev/null | head -n 1)"
    fi
    [ -z "$f" ] ||
      die "agy would load your plugins ($c/plugins) during reviews, and they can run code. Uninstall them (agy plugin uninstall) or use another reviewer."
  fi
  return 0
}

# A folder agy will read, and its parents up to its git root: refuse any agy config there.
agy_folder_check() { # DIR WHAT
  local d top name
  d="$(cd -P "$1" 2>/dev/null && pwd -P)" || return 0
  top="$(git -C "$d" rev-parse --show-toplevel 2>/dev/null)" || top="$d"
  top="$(cd -P "$top" 2>/dev/null && pwd -P)" || top="$d"
  while :; do
    for name in $AGY_CONFIG_DIRS; do
      [ ! -e "$d/$name" ] && [ ! -L "$d/$name" ] || agy_config_dir_check "$d/$name" "$2"
    done
    [ ! -e "$d/.gemini/config.json" ] && [ ! -L "$d/.gemini/config.json" ] ||
      die "agy would load $(clean_text "$d/.gemini/config.json") from the $2, which can start code (MCP servers) and add instructions. Review this repo with another reviewer (codex or claude)."
    [ "$d" = "$top" ] || [ "$d" = / ] && break
    d="$(dirname "$d")"
  done
  return 0
}

# An agy config folder (.agents/ and the like) may hold only skill text: skills/, its
# subfolders, and regular, non-executable .md/.markdown/.txt files or dotfiles with no
# other dot (.openspec-target, .gitkeep) under it. Anything else, a symlink anywhere
# included, refuses (fail closed), as does a folder that can't be fully listed. find runs
# from inside the folder, so its path is never a pattern, and its stderr is dropped, so the
# first line of a failure is always this message.
agy_config_dir_check() { # DIR WHAT
  local out last=" Review this repo with another reviewer (codex or claude)."
  { [ -d "$1" ] && [ ! -L "$1" ]; } ||
    die "agy would load $(clean_text "$1") from the $2. agy can start code from its config, so only skill text files (.agents/skills/<name>/*.md or .txt) are allowed there.$last"
  out="$( (cd -P -- "$1" && find -P . -mindepth 1 \
    ! \( -path ./skills -type d \) \
    ! \( -path './skills/*' -type d \) \
    ! \( -path './skills/*' -type f ! -perm -100 ! -perm -010 ! -perm -001 \
    \( -name '*.md' -o -name '*.markdown' -o -name '*.txt' -o \( -name '.*' ! -name '.*.*' \) \) \) \
    -print) 2>/dev/null)" ||
    die "agy config folder $(clean_text "$1") in the $2 can't be fully read, so rex-pair can't check it.$last"
  out="${out%%$'\n'*}"
  [ -z "$out" ] ||
    die "agy would load $(clean_text "$1/${out#./}") from the $2. agy can start code from its config, so only skill text files (.agents/skills/<name>/*.md or .txt) are allowed there.$last"
  return 0
}

reviewer_check() {
  local bin h flag flags="--print --input-format --output-format --settings --sandbox --add-dir --conversation"
  reviewer_opt_check "$AGY_MODEL_VAR" "$REVIEWER_MODEL" model
  # shellcheck disable=SC2086 # the list is a fixed literal
  reviewer_opt_check "$AGY_EFFORT_VAR" "$REVIEWER_EFFORT" effort $REVIEWER_EFFORTS
  [ -n "$REVIEWER_MODEL" ] && flags="$flags --model"
  [ -n "$REVIEWER_EFFORT" ] && flags="$flags --effort"
  bin="$(reviewer_bin)"
  command -v "$bin" >/dev/null 2>&1 || die "agy is not on PATH (or set REX_PAIR_AGY_BIN). Install the Antigravity CLI and run agy once to sign in."
  h="$("$bin" --help 2>&1)"
  for flag in $flags; do
    case "$h" in *"$flag"*) ;; *) die "this agy has no '$flag'; update agy (agy update)." ;; esac
  done
  agy_user_check
  # The repo a review reads (open sets it), so a round skips agy before it starts.
  if [ -n "${REX_PAIR_REPO:-}" ]; then
    agy_folder_check "$REX_PAIR_REPO" repo
    local g
    agy_git_dirs "$REX_PAIR_REPO"
    for g in ${AGY_GIT_DIRS[@]+"${AGY_GIT_DIRS[@]}"}; do agy_folder_check "$g" "repo's git folder"; done
  fi
  # Last: the safety checks above need no network.
  [ -z "$REVIEWER_MODEL" ] || agy_model_check "$bin"
  return 0
}

# `agy models` fetches over the network, so it gets 10 seconds (REX_PAIR_TEST_AGY_MODELS_WAIT
# in tests). Fails on timeout or error.
agy_models() { # BIN
  local limit="${REX_PAIR_TEST_AGY_MODELS_WAIT:-10}"
  case "$limit" in '' | *[!0-9]*) limit=10 ;; esac
  run_limited "$limit" "$1" models 2>/dev/null
}

# The model must be one `agy models` lists (its first column; "Fetching..." goes to stderr).
# If agy can't list them (offline, slow, an older agy), don't refuse: the run reports its own
# error.
agy_model_check() { # BIN
  local out
  out="$(agy_models "$1")" || return 0
  out="$(printf '%s\n' "$out" | awk -F'\t' 'NF { print $1 }')"
  [ -n "$out" ] || return 0
  printf '%s\n' "$out" | grep -Fxq -- "$REVIEWER_MODEL" ||
    die "$AGY_MODEL_VAR is $(clean_text "$REVIEWER_MODEL"), which agy doesn't list. Run agy models to see them."
}

# The repo's git folders that lie outside it (a worktree's shared .git and its own folder,
# a separate git dir): sets AGY_GIT_DIRS, fewest first. A folder inside the repo, or inside
# one already listed, adds nothing. In a worktree, the main checkout is checked for agy
# config too (it usually has the same files). Paths from git may be relative: cd -P from
# the repo resolves them (no --path-format, which older git lacks).
AGY_GIT_DIRS=()
agy_git_dirs() { # REPO
  local repo top out common own d
  AGY_GIT_DIRS=()
  repo="$(cd -P "$1" 2>/dev/null && pwd -P)" || return 0
  top="$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" || return 0
  top="$(cd -P "$top" 2>/dev/null && pwd -P)" || return 0
  out="$(git -C "$repo" rev-parse --git-common-dir --git-dir 2>/dev/null)" || return 0
  common="$(cd "$repo" 2>/dev/null && cd -P "${out%%$'\n'*}" 2>/dev/null && pwd -P)" || return 0
  own="$(cd "$repo" 2>/dev/null && cd -P "${out#*$'\n'}" 2>/dev/null && pwd -P)" || own="$common"
  for d in "$common" "$own"; do
    case "$d/" in "$top"/* | "$repo"/*) continue ;; esac
    case " ${AGY_GIT_DIRS[*]-} " in *" $d "*) continue ;; esac
    [ "${#AGY_GIT_DIRS[@]}" -gt 0 ] && case "$d/" in "${AGY_GIT_DIRS[0]}"/*) continue ;; esac
    AGY_GIT_DIRS+=("$d")
  done
  # A worktree: the main checkout holds the shared .git.
  [ "${common##*/}" != .git ] || [ "${#AGY_GIT_DIRS[@]}" -eq 0 ] ||
    agy_folder_check "$(dirname "$common")" "main checkout"
  return 0
}

# The prompt arrives on stdin and leaves as one stream-json input message: a fixed script,
# with agy's argv passed through as "$@".
agy_argv() { # REPO REVIEW_DIR [extra...]
  local repo="$1" dir="$2"
  shift 2
  agy_folder_check "$repo" repo
  agy_folder_check "$dir" "review folder"
  local g gits=()
  agy_git_dirs "$repo"
  for g in ${AGY_GIT_DIRS[@]+"${AGY_GIT_DIRS[@]}"}; do
    agy_folder_check "$g" "repo's git folder"
    gits+=(--add-dir "$g")
  done
  # shellcheck disable=SC2016 # expanded by that sh
  REVIEWER_ARGV=(sh -c 'jq -Rsc "{event: \"user\", message: {content: .}}" | exec "$@"' rex-pair-agy
    "$(reviewer_bin)" -p= --input-format stream-json --output-format stream-json
    --settings "$AGY_SETTINGS" --sandbox --add-dir "$dir" ${gits[@]+"${gits[@]}"})
  [ -n "$REVIEWER_MODEL" ] && REVIEWER_ARGV+=(--model "$REVIEWER_MODEL")
  [ -n "$REVIEWER_EFFORT" ] && REVIEWER_ARGV+=(--effort "$REVIEWER_EFFORT")
  [ $# -gt 0 ] && REVIEWER_ARGV+=("$@")
  return 0
}

reviewer_argv_new() { agy_argv "$2" "$3"; }                        # OUT REPO REVIEW_DIR
reviewer_argv_resume() { agy_argv "$3" "$4" --conversation "$1"; } # SESSION OUT REPO REVIEW_DIR

# Events are read line by line and non-JSON lines skipped.
agy_events() { # EVENTS JQ-PROGRAM (run over the array of events)
  jq -n -R -r "[inputs | fromjson? | select(type == \"object\")] as \$e | \$e | $2" "$1" 2>/dev/null
}

reviewer_session_id() {
  # shellcheck disable=SC2016 # jq program
  agy_events "$1" 'map(select(.event == "init") | .conversation_id // empty | strings | select(test("^[A-Za-z0-9-]{1,64}$"))) | last // empty'
}

# Only after a successful result: its response.
reviewer_final_message() { # EVENTS OUT
  local text
  # shellcheck disable=SC2016 # $r is a jq variable
  text="$(agy_events "$1" '(map(select(.event == "result")) | last | .result // {}) as $r
    | if ($r.status // "") == "SUCCESS" then ($r.response // "" | tostring) else empty end')"
  [ -n "$text" ] || return 0
  printf '%s\n' "$text" >"$2"
}

reviewer_error() {
  # shellcheck disable=SC2016 # $r is a jq variable
  agy_events "$1" '(map(select(.event == "result")) | last | .result // null) as $r
    | if $r != null and ($r.status // "") != "SUCCESS"
      then ($r.error // "agy ended with an error (no message)" | tostring) else empty end'
}

reviewer_prompt_note() {
  printf '%s' "you can read files but cannot write them or run commands, so you cannot run the tests; never claim a test result you did not see."
}

reviewer_view_filter() {
  cat <<'JQ'
if .event == "init" then "agy session " + (.conversation_id // "" | tostring)
elif .event == "step_update" and .step_update.step_type == "tool" and .step_update.state == "ACTIVE" then
  "[" + (.step_update.tool_name // "" | tostring) + "] "
  + ((.step_update.tool_info.parameters // {}) | if type == "object" then ([.[] | strings] | first // "") else "" end | .[0:160])
elif .event == "result" then (.result.response // .result.error // "" | tostring)
else empty end
JQ
}
