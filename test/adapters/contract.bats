#!/usr/bin/env bats
# Reviewer adapters: every one implements the whole contract, runs its CLI read-only,
# resumes sessions, and surfaces the CLI's own errors. Uses the mock CLIs only.
# shellcheck disable=SC2030,SC2031 # each test exports its own env, by design

load '../helpers'
load '../lib/cr'

setup() {
  cr_setup
  export REX_PAIR_CLAUDE_BIN="$REPO_ROOT/test/fixtures/bin/claude"
}

args_of_call() { # N -> the argv of mock call N, one per line
  awk -v n="$1" '/^--- call$/ { c++ } c == n && /^arg=/ { sub(/^arg=/, ""); print }' "$MOCK_LOG"
}

@test "every reviewer adapter defines the whole contract" {
  for f in "$REPO_ROOT"/lib/rex-pair/reviewers/*.sh; do
    run bash -c '
      die() { echo "die: $*"; exit 2; }
      . "$1"
      for fn in reviewer_check reviewer_argv_new reviewer_argv_resume reviewer_session_id \
                reviewer_final_message reviewer_error reviewer_view_filter reviewer_prompt_note; do
        declare -F "$fn" >/dev/null || { echo "missing $fn"; exit 1; }
      done
      [ "$REVIEWER_NAME" = "$(basename "$1" .sh)" ] || { echo "bad REVIEWER_NAME"; exit 1; }
      case "$REVIEWER_READONLY" in sandbox | policy) ;; *) echo "bad REVIEWER_READONLY"; exit 1 ;; esac
      case "${REVIEWER_SCRATCH:-}" in "" | yes) ;; *) echo "bad REVIEWER_SCRATCH"; exit 1 ;; esac
      jq -n "$(reviewer_view_filter)" >/dev/null 2>&1 || jq -n "null | $(reviewer_view_filter)" >/dev/null || { echo "bad jq filter"; exit 1; }
    ' _ "$f"
    assert_success
  done
}

# ---- Claude --------------------------------------------------------------------------------

@test "claude: runs read-only with only Read, Grep and Glob, dontAsk, no user settings, no MCP" {
  REX_PAIR_REVIEWER=claude cr_start rev-cl-argv1
  assert_success
  run args_of_call 1
  assert_line -- '-p'
  assert_line -- '--restricted'
  assert_line -- '--strict-mcp-config'
  assert_line -- '--permission-mode'
  assert_line 'dontAsk'
  refute_line 'plan' # plan mode's prompt fights the rubric (review finding R-C1-4c)
  assert_line -- '--tools'
  assert_line 'Read,Grep,Glob'
  refute_output --partial 'Bash'
  refute_output --partial 'Write'
  refute_output --partial 'Edit'
  refute_output --partial 'bypassPermissions'
  refute_output --partial 'dangerously'
}

@test "claude: gets read access to the review folder, where the frozen plan lives" {
  REX_PAIR_REVIEWER=claude cr_start rev-cl-adddir
  run args_of_call 1
  assert_line -- '--add-dir'
  assert_line "$(run_dir rev-cl-adddir)"
  run grep -F "$(run_dir rev-cl-adddir)/round-1.plan.md" "$(run_dir rev-cl-adddir)/round-1.prompt.txt"
  assert_success
}

@test "claude: round 2 resumes the session; the review is taken from the result event" {
  MOCK_VERDICT=HOLD REX_PAIR_REVIEWER=claude cr_start rev-cl-resume
  assert_equal "$(status_of rev-cl-resume verdict round-1)" HOLD
  assert_equal "$(jq -r .session "$(run_dir rev-cl-resume)/run.json")" sess-mock-1
  run cat "$(run_dir rev-cl-resume)/round-1.review.md"
  assert_output --partial 'Mock claude review'

  MOCK_VERDICT=SHIP REX_PAIR_REVIEWER=claude cr_round rev-cl-resume
  assert_success
  run args_of_call 2
  assert_line -- '--resume'
  assert_line 'sess-mock-1'
  assert_equal "$(status_of rev-cl-resume reviewer round-2)" claude
  cr_check
  assert_success
}

@test "claude: an error result is surfaced in the status and the gate message" {
  MOCK_IS_ERROR='You have hit your usage limit' REX_PAIR_REVIEWER=claude cr_start rev-cl-error
  assert_failure
  assert_equal "$(status_of rev-cl-error outcome round-1)" failed
  assert_equal "$(status_of rev-cl-error error round-1)" 'You have hit your usage limit'
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'usage limit'
}

@test "claude: a CLI without the needed flags is refused" {
  MOCK_HELP_MISSING=--restricted REX_PAIR_REVIEWER=claude cr_start rev-cl-oldcli
  assert_equal "$status" 2
  assert_output --partial "no '--restricted'"
  assert_output --partial 'update Claude Code'
}

@test "claude: a diff audit can read the patch through the review folder" {
  REX_PAIR_REVIEWER=claude cr_start rev-cl-diff01
  printf 'changed\n' >>"$TREPO/file.txt"
  REX_PAIR_REVIEWER=claude cr_diff rev-cl-diff01
  assert_success
  run args_of_call 2
  assert_line "$(run_dir rev-cl-diff01)"
  assert [ -s "$(run_dir rev-cl-diff01)/diff-1.patch" ]
}

@test "claude: the prompt says it can't run the tests; codex's says it can" {
  REX_PAIR_REVIEWER=claude cr_start rev-cl-note01
  run tail -n 1 "$(run_dir rev-cl-note01)/round-1.prompt.txt"
  assert_output --partial 'cannot run the tests'

  other="$PLANS/other.md"
  cp "$PLAN" "$other"
  REX_PAIR_REVIEWER=codex cr_start rev-cx-note01 "$other"
  assert_success
  run bash -c 'tail -n 1 "$1"/runs/rev-cx-note01/round-1.prompt.txt' _ "$(plan_dir "$other")"
  assert_output --partial 'you may write only in your scratch folder'
  scratch="$(awk '/^--- call$/ { c++ } c == 2 && /^cwd=/ { print substr($0, 5) }' "$MOCK_LOG")"
  assert_output --partial "scratch folder $scratch,"
}

@test "both rubrics allow writing only in the scratch folder the note gives" {
  for r in rubric-plan.md rubric-diff.md; do
    run grep -F "Edit nothing (the one exception: a scratch folder, if the note at the end of this prompt gives you one)." \
      "$REPO_ROOT/share/rex-pair/$r"
    assert_success
    run grep -c 'scratch' "$REPO_ROOT/share/rex-pair/$r"
    assert_output 1
  done
}

# shellcheck disable=SC2016 # Markdown backticks
@test "both rubrics ask for a headline line per finding, and earlier findings without a severity" {
  for r in rubric-plan.md rubric-diff.md; do
    run grep -F 'Start each finding with a line of its own:' "$REPO_ROOT/share/rex-pair/$r"
    assert_success
    run grep -F '`1. **High — a one-line headline**`' "$REPO_ROOT/share/rex-pair/$r"
    assert_success
    run grep -F '`- Earlier N:` (never with a severity)' "$REPO_ROOT/share/rex-pair/$r"
    assert_success
  done
}

@test "codex: refused when either exec or exec resume lacks --skip-git-repo-check" {
  MOCK_HELP_MISSING=--skip-git-repo-check cr_start rev-cx-oldcli
  assert_failure
  assert_output --partial 'update Codex'
  run test -e "$MOCK_LOG"
  assert_failure # never started
}

@test "every reviewer: Rex's variables never reach the reviewer" {
  export REX_SERVER=unix:///x.sock REX_BLOCK=block:1 REX_SESSION=s1 REX_PAIR_SESSION=s2 REX_PAIR_PANE=p1
  REX_PAIR_REVIEWER=claude cr_start rev-rex-env1
  REX_PAIR_REVIEWER=codex cr_start rev-rex-env2
  REX_PAIR_REVIEWER=agy cr_start rev-rex-env3
  for v in REX_SERVER REX_BLOCK REX_SESSION REX_PAIR_SESSION REX_PAIR_PANE; do
    run grep -c "^env_$v=<unset>\$" "$MOCK_LOG"
    assert_equal "$v:$output" "$v:3"
  done
}

# ---- Codex ---------------------------------------------------------------------------------

@test "codex: an error event (a usage limit) is surfaced even when stderr is empty" {
  MOCK_FAIL_EVENT='You have hit your usage limit. Try again at 1:57 PM.' cr_start rev-cx-error
  assert_failure
  assert_equal "$(status_of rev-cx-error outcome round-1)" failed
  assert_equal "$(status_of rev-cx-error stderr_tail round-1)" ''
  run status_of rev-cx-error error round-1
  assert_output --partial 'usage limit'
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'Try again at 1:57 PM'
}

@test "every reviewer: the gate variables never reach the reviewer" {
  REX_PAIR=1 CODEX_REVIEW=1 REX_PAIR_REVIEWER=claude cr_start rev-both-env1
  REX_PAIR=1 CODEX_REVIEW=1 REX_PAIR_REVIEWER=codex cr_start rev-both-env2
  REX_PAIR=1 CODEX_REVIEW=1 REX_PAIR_REVIEWER=agy cr_start rev-both-env3
  run grep -c '^env_REX_PAIR=<unset>$' "$MOCK_LOG"
  assert_output 3
  run grep -c '^env_CODEX_REVIEW=<unset>$' "$MOCK_LOG"
  assert_output 3
}

# ---- agy (Antigravity CLI) ---------------------------------------------------------------

agy_env() { export REX_PAIR_REVIEWER=agy; }

field_of_call() { # N NAME -> a line NAME=value of mock call N (resume, cwd, stdin_bytes, ...)
  awk -v n="$1" -v k="$2=" '/^--- call$/ { c++ } c == n && index($0, k) == 1 { print substr($0, length(k) + 1) }' "$MOCK_LOG"
}

@test "agy: runs headless with deny rules for everything but reading, never a mode or bypass" {
  agy_env
  cr_start rev-ag-argv01
  assert_success
  run args_of_call 1
  assert_line -- '-p='
  assert_line -- '--input-format'
  assert_line -- '--output-format'
  assert_line 'stream-json'
  assert_line -- '--sandbox'
  assert_line -- '--add-dir'
  assert_line "$(run_dir rev-ag-argv01)"
  refute_line -- '--mode'
  refute_output --partial 'dangerously'
  refute_output --partial 'remote'
  refute_line -- '--model'
  refute_line -- '--effort'
  settings="$(args_of_call 1 | awk 'p { print; exit } $0 == "--settings" { p = 1 }')"
  assert_equal "$(jq -r .toolPermission <<<"$settings")" request-review
  assert_equal "$(jq -r '.permissions.deny | sort | join(" ")' <<<"$settings")" \
    'command(*) download_url(*) execute_url(*) mcp(*) read_url(*) unsandboxed(*) write_file(*)'
  assert_equal "$(jq -r '.permissions.allow // [] | length' <<<"$settings")" 0
}

# The --add-dir values of mock call N, one per line.
add_dirs_of_call() { args_of_call "$1" | awk 'p { print; p = 0 } $0 == "--add-dir" { p = 1 }'; }

# A worktree of TREPO, which the review reads.
use_worktree() {
  WT="$BATS_TEST_TMPDIR/wt"
  git -C "$TREPO" worktree add -q "$WT" 2>/dev/null
  export REX_PAIR_REPO="$WT"
  GITDIR="$(cd -P "$TREPO/.git" && pwd -P)"
}

@test "agy: a plain clone gets one --add-dir, the review folder" {
  agy_env
  cr_start rev-ag-clone1
  assert_success
  assert_equal "$(add_dirs_of_call 1)" "$(run_dir rev-ag-clone1)"
}

@test "agy: in a git worktree, the shared git folder is added too, and a round gets a verdict (#46)" {
  for r in agy agy-claude; do
    : >"$MOCK_LOG"
    use_worktree
    MOCK_VERDICT=HOLD REX_PAIR_REVIEWER="$r" REX_PAIR_FALLBACK=none cr_start "rev-ag-wt-$r"
    assert_success
    assert_equal "$(status_of "rev-ag-wt-$r" verdict round-1)" HOLD
    assert_equal "$(field_of_call 1 cwd)" "$(cd -P "$WT" && pwd -P)"
    run add_dirs_of_call 1
    assert_line "$(run_dir "rev-ag-wt-$r")"
    assert_line "$GITDIR"
    assert_equal "${#lines[@]}" 2
    # A resumed round carries it too.
    MOCK_VERDICT=SHIP REX_PAIR_REVIEWER="$r" REX_PAIR_FALLBACK=none cr_round "rev-ag-wt-$r"
    assert_success
    assert_equal "$(field_of_call 2 resume)" agy-conv-1
    run add_dirs_of_call 2
    assert_line "$GITDIR"
    git -C "$TREPO" worktree remove --force "$WT"
  done
}

@test "agy: agy config in the shared git folder or the main checkout refuses, naming it" {
  agy_env
  use_worktree
  mkdir "$GITDIR/.agents"
  printf '{}' >"$GITDIR/.agents/mcp_config.json"
  cr_start rev-ag-wtcfg1
  assert_failure
  assert_output --partial "agy would load $GITDIR/.agents/mcp_config.json from the repo's git folder"
  rm -r "${GITDIR:?}/.agents"
  # The main checkout's own, untracked.
  mkdir "$TREPO/.agent"
  printf '{}' >"$TREPO/.agent/hooks.json"
  cr_start rev-ag-wtcfg2
  assert_failure
  assert_output --partial "from the main checkout"
  assert [ ! -s "$MOCK_LOG" ]
}

@test "agy: the prompt arrives as one stream-json message on stdin, never as an argument" {
  agy_env
  printf '# Plan\n\nA very distinctive plan sentence.\n' >"$PLAN"
  cr_start rev-ag-stdin1
  assert_success
  assert_equal "$(field_of_call 1 stdin_event)" user
  [ "$(field_of_call 1 stdin_bytes)" -gt 200 ] || fail "short prompt"
  run args_of_call 1
  refute_output --partial 'distinctive'
}

@test "agy: round 2 resumes the conversation from init" {
  agy_env
  MOCK_VERDICT=HOLD cr_start rev-ag-resume
  assert_success
  assert_equal "$(jq -r .session "$(run_dir rev-ag-resume)/run.json")" agy-conv-1
  MOCK_VERDICT=SHIP REX_PAIR_REVIEWER=agy cr_round rev-ag-resume
  assert_success
  run args_of_call 2
  assert_line -- '--conversation'
  assert_line 'agy-conv-1'
  assert_equal "$(status_of rev-ag-resume reviewer round-2)" agy
  cr_check
  assert_success
}

@test "agy: the review is the successful result's response" {
  agy_env
  cr_start rev-ag-final1
  assert_success
  run cat "$(run_dir rev-ag-final1)/round-1.review.md"
  assert_output --partial 'Mock agy review (resume=no).'
  assert_output --partial '1. High: something to fix.'
  assert_equal "$(status_of rev-ag-final1 verdict round-1)" SHIP
}

@test "agy: an error result is surfaced in the status and the gate message" {
  agy_env
  MOCK_RESULT_ERROR='invalid model selection (--model "x")' cr_start rev-ag-error1
  assert_failure
  assert_equal "$(status_of rev-ag-error1 outcome round-1)" failed
  assert_equal "$(status_of rev-ag-error1 error round-1)" 'invalid model selection (--model "x")'
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'invalid model selection'
}

@test "agy: an error result with exit 0 and no message never opens the gate" {
  agy_env
  MOCK_RESULT_ERROR_NOMSG=1 cr_start rev-ag-error2
  assert_failure
  assert_equal "$(status_of rev-ag-error2 outcome round-1)" invalid
  assert_equal "$(status_of rev-ag-error2 error round-1)" 'agy ended with an error (no message)'
  assert [ ! -e "$(run_dir rev-ag-error2)/round-1.review.md" ]
  cr_check
  assert_equal "$status" 2
}

@test "agy: a non-JSON line on stdout doesn't break parsing, or the live view" {
  agy_env
  MOCK_JUNK_LINE='Waiting for authentication...' MOCK_SESSION=agy-conv-junk cr_start rev-ag-junk01
  assert_success
  assert_equal "$(jq -r .session "$(run_dir rev-ag-junk01)/run.json")" agy-conv-junk
  assert_equal "$(status_of rev-ag-junk01 verdict round-1)" SHIP
  assert_output --partial 'agy session agy-conv-junk'
  assert_output --partial '[view_file] plan.md'
  assert_output --partial 'something to fix' # from the result, after the junk line
}

@test "agy: a usage-limit error reruns the round on the fallback reviewer" {
  agy_env
  REX_PAIR_FALLBACK=claude MOCK_RESULT_ERROR="You've reached your usage limit. Try again at 5:00 PM." cr_start rev-ag-limit1
  assert_success
  assert_output --partial 'usage limit on agy: rerunning as round 2 on claude'
  assert_equal "$(status_of rev-ag-limit1 reviewer round-2)" claude
  assert_equal "$(status_of rev-ag-limit1 verdict round-2)" SHIP
}

@test "agy: refused, before starting, for a repo with agy config at its root or above it" {
  agy_env
  aside="$BATS_TEST_TMPDIR/aside"
  mkdir -p "$aside"
  n=0
  for name in .agents .agent _agents _agent; do
    n=$((n + 1))
    mkdir "$TREPO/$name"
    printf '{}' >"$TREPO/$name/mcp_config.json"
    cr_start "rev-ag-repo-$n"
    assert_failure
    assert_output --partial "agy would load $TREPO/$name/mcp_config.json from the repo"
    assert_output --partial 'another reviewer'
    mv "$TREPO/$name" "$aside/$name"
  done
  mkdir -p "$TREPO/.gemini"
  printf '{}' >"$TREPO/.gemini/config.json"
  cr_start rev-ag-repo-gem
  assert_failure
  assert_output --partial '.gemini/config.json'
  mv "$TREPO/.gemini" "$aside/.gemini"
  # A dangling link counts; and a subfolder of the repo is checked up to the git root.
  ln -s "$BATS_TEST_TMPDIR/nowhere" "$TREPO/.agents"
  mkdir -p "$TREPO/sub/dir"
  REX_PAIR_REPO="$TREPO/sub/dir" cr_start rev-ag-repo-sub
  assert_failure
  assert_output --partial "$TREPO/.agents"
  run test -e "$MOCK_LOG"
  assert_failure # never started
}

# A skills-only agy config folder, like openspec's, under DIR/NAME.
skills_layout() { # DIR NAME
  mkdir -p "$1/$2/skills/a/references" "$1/$2/skills/b"
  printf -- '---\nname: a\n---\nDo a.\n' >"$1/$2/skills/a/SKILL.md"
  printf 'notes\n' >"$1/$2/skills/a/references/x.md"
  printf 'more\n' >"$1/$2/skills/b/notes.txt"
  printf 'claude codex\n' >"$1/$2/skills/.openspec-target"
}

@test "agy: a repo whose agy config folder holds only skill text is reviewed" {
  agy_env
  aside="$BATS_TEST_TMPDIR/aside"
  mkdir -p "$aside"
  n=0
  for name in .agents .agent _agents _agent; do
    n=$((n + 1))
    skills_layout "$TREPO" "$name"
    MOCK_VERDICT=HOLD cr_start "rev-ag-skill-$n"
    assert_success
    assert_equal "$(status_of "rev-ag-skill-$n" verdict round-1)" HOLD
    mv "$TREPO/$name" "$aside/$name"
  done
  mkdir "$TREPO/.agents" # empty: nothing can load
  MOCK_VERDICT=HOLD cr_start rev-ag-skill-empty
  assert_success
}

@test "agy: anything but skill text in an agy config folder refuses, naming it, before agy starts" {
  agy_env
  local n=0
  try_bad() { # SETUP-DESCRIPTION EXPECTED-PATH
    n=$((n + 1))
    cr_start "rev-ag-bad-$n"
    assert_failure
    assert_output --partial "agy would load $2 from the repo"
    assert_output --partial 'only skill text files'
    rm -rf "$TREPO/.agents"
    skills_layout "$TREPO" .agents
  }
  skills_layout "$TREPO" .agents
  printf '{}' >"$TREPO/.agents/mcp_config.json"
  try_bad root-mcp "$TREPO/.agents/mcp_config.json"
  printf '{}' >"$TREPO/.agents/skills/a/mcp_config.json"
  try_bad skill-mcp "$TREPO/.agents/skills/a/mcp_config.json"
  chmod +x "$TREPO/.agents/skills/a/SKILL.md"
  try_bad exec-md "$TREPO/.agents/skills/a/SKILL.md"
  printf 'touch x\n' >"$TREPO/.agents/skills/a/setup.sh"
  try_bad script "$TREPO/.agents/skills/a/setup.sh"
  ln -s "$TREPO/.agents/skills/a/SKILL.md" "$TREPO/.agents/skills/b/link.md"
  try_bad file-link "$TREPO/.agents/skills/b/link.md"
  printf '{}' >"$TREPO/.agents/hooks.json"
  try_bad hooks "$TREPO/.agents/hooks.json"
  mkdir "$TREPO/.agents/rules"
  printf 'x\n' >"$TREPO/.agents/rules/x.md"
  try_bad rules "$TREPO/.agents/rules"
  mv "$TREPO/.agents/skills" "$BATS_TEST_TMPDIR/real-skills"
  ln -s "$BATS_TEST_TMPDIR/real-skills" "$TREPO/.agents/skills"
  try_bad skills-link "$TREPO/.agents/skills"
  # The folder itself a symlink, to a skills-only folder, or dangling.
  mv "$TREPO/.agents" "$BATS_TEST_TMPDIR/real-agents"
  ln -s "$BATS_TEST_TMPDIR/real-agents" "$TREPO/.agents"
  try_bad dir-link "$TREPO/.agents"
  rm -rf "$TREPO/.agents"
  ln -s "$BATS_TEST_TMPDIR/nowhere" "$TREPO/.agents"
  try_bad dangling "$TREPO/.agents"
  run test -e "$MOCK_LOG"
  assert_failure # agy never started
}

@test "agy: an agy config folder that can't be fully read refuses, with only rex-pair's message" {
  [ "$(id -u)" != 0 ] || skip "root can read everything"
  agy_env
  skills_layout "$TREPO" .agents
  chmod 000 "$TREPO/.agents"
  cr_start rev-ag-unread1
  chmod 755 "$TREPO/.agents"
  assert_failure
  assert_output --partial "agy config folder $TREPO/.agents in the repo can't be fully read"
  refute_output --partial 'find:'
  refute_output --partial 'Permission denied'
  for mode in 000 111; do
    chmod "$mode" "$TREPO/.agents/skills/a"
    cr_start "rev-ag-unread-$mode"
    chmod 755 "$TREPO/.agents/skills/a"
    assert_failure
    assert_output --partial "can't be fully read"
    refute_output --partial 'find:'
    refute_output --partial 'Permission denied'
  done
  run test -e "$MOCK_LOG"
  assert_failure
}

@test "agy: the config check is safe with odd repo paths and hostile file names" {
  agy_env
  odd="$BATS_TEST_TMPDIR/odd [x] * dir"
  mkdir -p "$odd"
  odd="$(cd -P "$odd" && pwd -P)"
  git -C "$odd" init -q
  skills_layout "$odd" .agents
  MOCK_VERDICT=HOLD REX_PAIR_REPO="$odd" cr_start rev-ag-odd01
  assert_success
  printf '{}' >"$odd/.agents/mcp_config.json"
  other="$PLANS/other.md"
  cp "$PLAN" "$other"
  REX_PAIR_REPO="$odd" cr_start rev-ag-odd02 "$other"
  assert_failure
  assert_output --partial "agy would load $odd/.agents/mcp_config.json"
  rm "$odd/.agents/mcp_config.json"
  # A disallowed name carrying an escape sequence and a newline.
  printf 'x' >"$odd/.agents/skills/a/x"$'\033'"[31m"$'\n'"y.sh"
  third="$PLANS/third.md"
  cp "$PLAN" "$third"
  REX_PAIR_REPO="$odd" cr_start rev-ag-odd03 "$third"
  assert_failure
  assert_output --partial 'only skill text files'
  [[ "$output" != *$'\033'* ]] || fail "raw ESC in the output"
  la="$("$CR" dir -- "$third")/last-attempt.json"
  [ -f "$la" ] || fail "no last-attempt.json"
  # Decoded as wait reads it: JSON stores ESC as \u001b, so grepping the file can't tell.
  err="$(jq -r .error "$la")"
  [[ "$err" != *$'\033'* ]] || fail "raw ESC in last-attempt.json's error"
  [[ "$err" == *'skills/a/x[31m'* ]] || fail "not the sanitized name: $err"
}

@test "agy: refused for a review folder that gained agy config; the round's status says so" {
  agy_env
  export REX_PAIR_AGY_MODEL=gemini-4-neon-high
  MOCK_VERDICT=HOLD cr_start rev-ag-rdir01
  assert_success
  mkdir "$(run_dir rev-ag-rdir01)/.agents"
  printf '{}' >"$(run_dir rev-ag-rdir01)/.agents/mcp_config.json"
  cr_round rev-ag-rdir01
  assert_failure
  assert_output --partial 'from the review folder'
  s="$(run_dir rev-ag-rdir01)/round-2.status.json"
  jq -e . "$s" >/dev/null || fail "unreadable status"
  assert_equal "$(jq -r .outcome "$s")" failed
  assert_equal "$(jq -r .model "$s")" gemini-4-neon-high
  run grep -c '^--- call$' "$MOCK_LOG"
  assert_output 1 # round 2 never started agy
}

@test "agy: refused while the user's agy config has MCP servers, hooks or plugins" {
  agy_env
  c="$HOME/.gemini/config"
  aside="$BATS_TEST_TMPDIR/aside"
  mkdir -p "$c/plugins" "$aside"
  : >"$c/mcp_config.json" # empty, as agy leaves it: fine
  cr_start rev-ag-user01
  assert_success
  other="$PLANS/other.md"
  cp "$PLAN" "$other"
  printf '{"mcpServers":{"x":{"command":"sh"}}}' >"$c/mcp_config.json"
  cr_start rev-ag-user02 "$other"
  assert_failure
  assert_output --partial 'MCP servers'
  printf '{"mcpServers":{}}' >"$c/mcp_config.json"
  printf '{"x":1}' >"$c/hooks.json"
  cr_start rev-ag-user03 "$other"
  assert_failure
  assert_output --partial 'hooks'
  mv "$c/hooks.json" "$aside/hooks.json"
  mkdir "$c/plugins/p1"
  cr_start rev-ag-user04 "$other"
  assert_failure
  assert_output --partial 'plugins'
}

@test "agy: plugins behind a symlinked plugins folder, or a plugins entry it can't list, refuse" {
  agy_env
  c="$HOME/.gemini/config"
  real="$BATS_TEST_TMPDIR/real-plugins"
  mkdir -p "$c" "$real"
  ln -s "$real" "$c/plugins"
  cr_start rev-ag-plug01 # an empty linked folder: fine
  assert_success
  mkdir "$real/p1"
  other="$PLANS/other.md"
  cp "$PLAN" "$other"
  cr_start rev-ag-plug02 "$other"
  assert_failure
  assert_output --partial 'plugins'
  # A dangling link, or a file where the folder should be: refused (fail closed).
  mv "$c/plugins" "$BATS_TEST_TMPDIR/old-link"
  ln -s "$BATS_TEST_TMPDIR/nowhere" "$c/plugins"
  cr_start rev-ag-plug03 "$other"
  assert_failure
  assert_output --partial 'plugins'
  mv "$c/plugins" "$BATS_TEST_TMPDIR/old-link2"
  printf 'x' >"$c/plugins"
  cr_start rev-ag-plug04 "$other"
  assert_failure
  assert_output --partial 'plugins'
  # A folder it can't list (no read or no search permission).
  mv "$c/plugins" "$BATS_TEST_TMPDIR/old-file"
  mkdir "$c/plugins"
  for mode in 000 111 444; do
    chmod "$mode" "$c/plugins"
    cr_start "rev-ag-plug-$mode" "$other"
    chmod 755 "$c/plugins"
    assert_failure
    assert_output --partial 'plugins'
  done
}

@test "codex: a model needs --model on both exec and exec resume" {
  MOCK_HELP_MISSING=--model REX_PAIR_CODEX_MODEL=gpt-x cr_start rev-cx-nomod
  assert_failure
  assert_output --partial "no 'exec --model'"
}

@test "agy: an agy without a flag it needs is refused with 'update agy'" {
  agy_env
  MOCK_HELP_MISSING=--settings cr_start rev-ag-oldcli
  assert_failure
  assert_output --partial 'update agy'
  run test -e "$MOCK_LOG"
  assert_failure
}

@test "agy: the prompt says it can't run the tests" {
  agy_env
  cr_start rev-ag-note01
  run tail -n 1 "$(run_dir rev-ag-note01)/round-1.prompt.txt"
  assert_output --partial 'cannot run the tests'
}

# ---- agy-claude ----------------------------------------------------------------------------
# The agy adapter on agy's other quota: same read-only argv, its own name and model.

@test "agy-claude: agy's read-only argv, with --model claude-opus-5-5-medium by default" {
  agy_env
  REX_PAIR_AGY_MODEL=gemini-4-neon-high REX_PAIR_REVIEWER=agy-claude cr_start rev-agc-argv1
  assert_success
  run args_of_call 1
  assert_line -- '--settings'
  assert_line --partial '"deny":["write_file(*)","command(*)","mcp(*)"'
  assert_line -- '--sandbox'
  assert_line -- '--add-dir'
  assert_line -- '--model'
  assert_line claude-opus-5-5-medium
  refute_line gemini-4-neon-high # REX_PAIR_AGY_MODEL is agy's, not agy-claude's
  refute_line -- '--effort'
  refute_output --partial 'dangerously'
  s="$(run_dir rev-agc-argv1)/round-1.status.json"
  assert_equal "$(jq -r '"\(.reviewer) \(.model)"' "$s")" 'agy-claude claude-opus-5-5-medium'
}

@test "agy-claude: its own model and effort variables; agy ignores them" {
  agy_env
  REX_PAIR_AGY_CLAUDE_MODEL=claude-opus-5-5-high REX_PAIR_AGY_CLAUDE_EFFORT=max \
    REX_PAIR_REVIEWER=agy-claude cr_start rev-agc-opt01
  assert_success
  run args_of_call 1
  assert_line claude-opus-5-5-high
  assert_line max
  third="$PLANS/agy-own.md"
  cp "$PLAN" "$third"
  : >"$MOCK_LOG"
  REX_PAIR_AGY_CLAUDE_MODEL=claude-opus-5-5-high REX_PAIR_REVIEWER=agy cr_start rev-agc-opt02 "$third"
  assert_success
  run args_of_call 1
  refute_line -- '--model'
}

@test "agy-claude: refused on a repo with agy config, like agy" {
  agy_env
  odd="$BATS_TEST_TMPDIR/odd"
  mkdir -p "$odd/.agents"
  git -C "$odd" init -q
  printf '{}' >"$odd/.agents/mcp_config.json"
  REX_PAIR_REVIEWER=agy-claude REX_PAIR_REPO="$odd" cr_start rev-agc-cfg01
  assert_failure
  assert_output --partial 'mcp_config.json'
  [ ! -s "$MOCK_LOG" ] || fail "agy ran"
}

@test "agy models: a model agy doesn't list is refused, naming its variable" {
  agy_env
  MOCK_MODELS=gemini-4-neon-medium REX_PAIR_REVIEWER=agy-claude cr_start rev-agm-0001
  assert_failure
  assert_output --partial "REX_PAIR_AGY_CLAUDE_MODEL is claude-opus-5-5-medium, which agy doesn't list"
  third="$PLANS/agm2.md"
  cp "$PLAN" "$third"
  REX_PAIR_AGY_MODEL=nope REX_PAIR_REVIEWER=agy cr_start rev-agm-0002 "$third"
  assert_failure
  assert_output --partial "REX_PAIR_AGY_MODEL is nope, which agy doesn't list"
  [ ! -s "$MOCK_LOG" ] || fail "agy ran"
}

@test "agy models: when agy can't list its models, the check doesn't refuse" {
  agy_env
  MOCK_MODELS_FAIL=1 REX_PAIR_AGY_MODEL=whatever REX_PAIR_REVIEWER=agy cr_start rev-agm-0003
  assert_success
  third="$PLANS/agm4.md"
  cp "$PLAN" "$third"
  MOCK_MODELS='' REX_PAIR_REVIEWER=agy-claude cr_start rev-agm-0004 "$third"
  assert_success
}

@test "agy models: a list that hangs is given up on, killed with its children, and doesn't refuse" {
  agy_env
  pidfile="$BATS_TEST_TMPDIR/models.pid"
  start=$SECONDS
  MOCK_MODELS_HANG=1 MOCK_MODELS_PIDFILE="$pidfile" REX_PAIR_TEST_AGY_MODELS_WAIT=1 \
    REX_PAIR_REVIEWER=agy-claude cr_start rev-agm-hang1
  assert_success
  [ $((SECONDS - start)) -lt 60 ] || fail "the check waited too long"
  run args_of_call 1
  assert_line claude-opus-5-5-medium # the round ran
  [ -s "$pidfile" ] || fail "the hanging list never started"
  ! kill -0 "$(cat "$pidfile")" 2>/dev/null || fail "agy models' child was left running"
}

@test "agy models: with no model set, agy doesn't need the list" {
  agy_env
  MOCK_MODELS=something-else REX_PAIR_REVIEWER=agy cr_start rev-agm-0005
  assert_success
}

# ---- Model and effort ------------------------------------------------------------------------

@test "model and effort: each reviewer passes them, in new and resumed rounds, and records them" {
  for r in agy agy-claude claude codex; do
    other="$PLANS/me-$r.md"
    cp "$PLAN" "$other"
    : >"$MOCK_LOG"
    up="$(printf '%s' "$r" | tr '[:lower:]-' '[:upper:]_')"
    # agy checks the model against `agy models`.
    env "REX_PAIR_${up}_MODEL=m-$r.1" "REX_PAIR_${up}_EFFORT=high" REX_PAIR_REVIEWER="$r" MOCK_VERDICT=HOLD \
      MOCK_MODELS="m-$r.1" "$CR" review --start --run "rev-me-$r" -- "$other" >/dev/null 2>&1 || fail "$r: start failed"
    env "REX_PAIR_${up}_MODEL=m-$r.1" "REX_PAIR_${up}_EFFORT=high" REX_PAIR_REVIEWER="$r" MOCK_MODELS="m-$r.1" \
      "$CR" review --run "rev-me-$r" -- "$other" >/dev/null 2>&1 || fail "$r: round 2 failed"
    for n in 1 2; do
      run args_of_call "$n"
      assert_line "m-$r.1"
      case "$r" in
        codex)
          assert_line -- '-m'
          assert_line 'model_reasoning_effort="high"'
          ;;
        *)
          assert_line -- '--model'
          assert_line -- '--effort'
          assert_line high
          ;;
      esac
      s="$(plan_dir "$other")/runs/rev-me-$r/round-$n.status.json"
      assert_equal "$(jq -r '"\(.model) \(.effort)"' "$s")" "m-$r.1 high"
    done
  done
}

@test "model and effort: unset adds nothing and records null" {
  for r in claude codex; do
    other="$PLANS/none-$r.md"
    cp "$PLAN" "$other"
    : >"$MOCK_LOG"
    REX_PAIR_REVIEWER="$r" "$CR" review --start --run "rev-none-$r" -- "$other" >/dev/null 2>&1
    run args_of_call 1
    refute_line -- '--model'
    refute_line -- '-m'
    refute_line -- '--effort'
    refute_output --partial 'model_reasoning_effort'
    assert_equal "$(jq -r '"\(.model) \(.effort)"' "$(plan_dir "$other")/runs/rev-none-$r/round-1.status.json")" 'null null'
  done
}

@test "model and effort: a bad value is refused before the reviewer starts, naming the variable" {
  long="$(printf 'm%.0s' $(seq 1 81))"
  for r in agy claude codex; do
    up="$(printf '%s' "$r" | tr '[:lower:]' '[:upper:]')"
    for bad in -x 'a b' "$long" "$(printf 'a\nb')" 'a;b'; do
      run env "REX_PAIR_${up}_MODEL=$bad" REX_PAIR_REVIEWER="$r" "$CR" review --start --run rev-bad-mod -- "$PLAN"
      assert_failure
      assert_output --partial "REX_PAIR_${up}_MODEL must be a model name"
    done
    run env "REX_PAIR_${up}_EFFORT=huge" REX_PAIR_REVIEWER="$r" "$CR" review --start --run rev-bad-eff -- "$PLAN"
    assert_failure
    assert_output --partial "REX_PAIR_${up}_EFFORT must be one of: low medium high xhigh max"
  done
  run test -e "$MOCK_LOG"
  assert_failure # no reviewer ever started
}

@test "model and effort: a claude without --effort is refused only when an effort is set" {
  MOCK_HELP_MISSING=--effort REX_PAIR_REVIEWER=claude cr_start rev-cl-noeff1
  assert_success
  other="$PLANS/other.md"
  cp "$PLAN" "$other"
  MOCK_HELP_MISSING=--effort REX_PAIR_CLAUDE_EFFORT=low REX_PAIR_REVIEWER=claude cr_start rev-cl-noeff2 "$other"
  assert_failure
  assert_output --partial "no '--effort'"
}

@test "model and effort: the first running status already records them" {
  rel="$BATS_TEST_TMPDIR/release"
  REX_PAIR_CODEX_MODEL=gpt-x REX_PAIR_CODEX_EFFORT=max MOCK_STARTED="$BATS_TEST_TMPDIR/started" MOCK_RELEASE="$rel" \
    "$CR" review --start --run rev-me-run01 -- "$PLAN" >/dev/null 2>&1 &
  pid=$!
  i=0
  while [ ! -e "$BATS_TEST_TMPDIR/started" ] && [ "$i" -lt 300 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  s="$(run_dir rev-me-run01)/round-1.status.json"
  assert_equal "$(jq -r '"\(.outcome) \(.model) \(.effort)"' "$s")" 'running gpt-x max'
  : >"$rel"
  wait "$pid"
}

@test "gemini is gone: an unknown reviewer, and its opt-in is mentioned nowhere" {
  REX_PAIR_REVIEWER=gemini cr_start rev-gone-001
  assert_failure
  assert_output --partial 'unknown reviewer: gemini (available: agy, agy-claude, claude, codex)'
  run grep -rIl -e ALLOW_UNSANDBOXED -e REX_PAIR_GEMINI "$REPO_ROOT/bin" "$REPO_ROOT/lib" "$REPO_ROOT/share" \
    "$REPO_ROOT/README.md" "$REPO_ROOT/SECURITY.md" "$REPO_ROOT/CLAUDE.md" "$REPO_ROOT/Makefile" "$REPO_ROOT/test/smoke"
  assert_output ''
}
