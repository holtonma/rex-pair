#!/usr/bin/env bats
# Reviewer adapters: every one implements the whole contract, runs its CLI read-only,
# resumes sessions, and surfaces the CLI's own errors. Uses the mock CLIs only.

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

  # Later rounds use the reviewer recorded at --start, whatever the environment says now.
  MOCK_VERDICT=SHIP REX_PAIR_REVIEWER=codex cr_round rev-cl-resume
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

@test "claude: REX_PAIR_CLAUDE_MODEL picks the model" {
  REX_PAIR_CLAUDE_MODEL=opus REX_PAIR_REVIEWER=claude cr_start rev-cl-model
  run args_of_call 1
  assert_line -- '--model'
  assert_line 'opus'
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
  assert_output --partial 'run read-only commands, such as the tests'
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

@test "both reviewers: the gate variables never reach the reviewer" {
  REX_PAIR=1 CODEX_REVIEW=1 REX_PAIR_REVIEWER=claude cr_start rev-both-env1
  REX_PAIR=1 CODEX_REVIEW=1 REX_PAIR_REVIEWER=codex cr_start rev-both-env2
  run grep -c '^env_REX_PAIR=<unset>$' "$MOCK_LOG"
  assert_output 2
  run grep -c '^env_CODEX_REVIEW=<unset>$' "$MOCK_LOG"
  assert_output 2
}
