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
  gem_env
  cr_start rev-rex-env3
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
  gem_env
  REX_PAIR=1 CODEX_REVIEW=1 cr_start rev-both-env3
  run grep -c '^env_REX_PAIR=<unset>$' "$MOCK_LOG"
  assert_output 3
  run grep -c '^env_CODEX_REVIEW=<unset>$' "$MOCK_LOG"
  assert_output 3
}

# ---- Gemini (experimental) -------------------------------------------------------------

# A gemini that passes reviewer_check: allowed, API-key auth, an empty system policy dir.
gem_env() {
  export REX_PAIR_REVIEWER=gemini REX_PAIR_ALLOW_UNSANDBOXED=1 GEMINI_API_KEY=test-key
  export REX_PAIR_TEST_GEMINI_SYSDIR="$BATS_TEST_TMPDIR/gemini-sys"
  mkdir -p "$REX_PAIR_TEST_GEMINI_SYSDIR"
}

env_of_call() { # N NAME -> the value the mock saw for env var NAME in call N
  awk -v n="$1" -v k="env_$2=" '/^--- call$/ { c++ } c == n && index($0, k) == 1 { print substr($0, length(k) + 1) }' "$MOCK_LOG"
}

@test "gemini: refused unless REX_PAIR_ALLOW_UNSANDBOXED=1, and never started" {
  gem_env
  unset REX_PAIR_ALLOW_UNSANDBOXED
  cr_start rev-gm-noallow
  assert_equal "$status" 2
  assert_output --partial 'experimental'
  assert_output --partial 'REX_PAIR_ALLOW_UNSANDBOXED=1'
  run grep -c -- '--- call' "$MOCK_LOG"
  refute_output 1
}

@test "gemini: refused without a usable auth mode" {
  gem_env
  unset GEMINI_API_KEY
  cr_start rev-gm-noauth1
  assert_equal "$status" 2
  assert_output --partial 'GEMINI_API_KEY'

  GOOGLE_API_KEY=k cr_start rev-gm-noauth2 # Gemini selects nothing from GOOGLE_API_KEY alone
  assert_equal "$status" 2
  assert_output --partial 'GEMINI_API_KEY'

  GOOGLE_GENAI_USE_VERTEXAI=true cr_start rev-gm-noauth3 # Vertex needs a key or project+location
  assert_equal "$status" 2
  assert_output --partial 'GEMINI_API_KEY'
}

@test "gemini: API-key mode strips inherited auth selectors, in new and resumed rounds" {
  gem_env
  export GEMINI_CLI_AUTH_OVERRIDE=oauth-personal GOOGLE_GENAI_USE_GCA=true GOOGLE_GENAI_USE_VERTEXAI=true
  MOCK_VERDICT=HOLD cr_start rev-gm-apikey
  assert_success
  MOCK_VERDICT=SHIP cr_round rev-gm-apikey
  assert_success
  for n in 1 2; do
    assert_equal "$(env_of_call "$n" GEMINI_CLI_AUTH_OVERRIDE)" '<unset>'
    assert_equal "$(env_of_call "$n" GOOGLE_GENAI_USE_GCA)" '<unset>'
    assert_equal "$(env_of_call "$n" GOOGLE_GENAI_USE_VERTEXAI)" '<unset>'
  done
  assert_equal "$(jq -r .security.auth.selectedType "$(run_dir rev-gm-apikey)/gemini-home/.gemini/settings.json")" gemini-api-key
}

@test "gemini: Vertex mode needs a key or project and location, and is written to settings" {
  gem_env
  unset GEMINI_API_KEY
  export GOOGLE_GENAI_USE_VERTEXAI=true
  GOOGLE_CLOUD_PROJECT=p GOOGLE_CLOUD_LOCATION=us-central1 cr_start rev-gm-vertex1
  assert_success
  assert_equal "$(jq -r .security.auth.selectedType "$(run_dir rev-gm-vertex1)/gemini-home/.gemini/settings.json")" vertex-ai
  assert_equal "$(env_of_call 1 GOOGLE_GENAI_USE_VERTEXAI)" true

  other="$PLANS/other.md"
  cp "$PLAN" "$other"
  GOOGLE_API_KEY=k cr_start rev-gm-vertex2 "$other"
  assert_success
  run jq -r .security.auth.selectedType "$(plan_dir "$other")/runs/rev-gm-vertex2/gemini-home/.gemini/settings.json"
  assert_output vertex-ai
}

@test "gemini: refused when a system admin policy would make Gemini ignore ours" {
  gem_env
  printf 'readme\n' >"$REX_PAIR_TEST_GEMINI_SYSDIR/README"
  cr_start rev-gm-sysok
  assert_success

  other="$PLANS/other.md"
  cp "$PLAN" "$other"
  printf '[[rule]]\n' >"$REX_PAIR_TEST_GEMINI_SYSDIR/corp.toml"
  cr_start rev-gm-sysbad "$other"
  assert_equal "$status" 2
  assert_output --partial 'would ignore'
}

@test "gemini: a hidden .toml or a dangling .toml link in the system policy dir also refuses" {
  gem_env
  printf '[[rule]]\n' >"$REX_PAIR_TEST_GEMINI_SYSDIR/.corp.toml" # a glob would miss it
  cr_start rev-gm-syshid
  assert_equal "$status" 2
  assert_output --partial 'would ignore'

  rm -f "$REX_PAIR_TEST_GEMINI_SYSDIR/.corp.toml"
  ln -s "$BATS_TEST_TMPDIR/nowhere" "$REX_PAIR_TEST_GEMINI_SYSDIR/corp.toml" # [ -e ] is false
  cr_start rev-gm-syslnk
  assert_equal "$status" 2
  assert_output --partial 'would ignore'
}

@test "gemini: a system policy dir that is a symlink is followed, as Gemini does" {
  gem_env
  real="$BATS_TEST_TMPDIR/real-policies"
  mkdir -p "$real"
  printf '[[rule]]\n' >"$real/corp.toml"
  rmdir "$REX_PAIR_TEST_GEMINI_SYSDIR"
  ln -s "$real" "$REX_PAIR_TEST_GEMINI_SYSDIR"
  cr_start rev-gm-sysdirl
  assert_equal "$status" 2
  assert_output --partial 'would ignore'
}

@test "gemini: a CLI without --admin-policy is refused" {
  gem_env
  MOCK_HELP_MISSING=--admin-policy cr_start rev-gm-oldcli
  assert_equal "$status" 2
  assert_output --partial "no '--admin-policy'"
  assert_output --partial 'update Gemini CLI'
}

@test "gemini: runs with the admin policy, default approval, no extensions or MCP; never plan, yolo or trust" {
  gem_env
  cr_start rev-gm-argv01
  assert_success
  run args_of_call 1
  assert_line -- '--approval-mode'
  assert_line 'default'
  assert_line -- '--admin-policy'
  assert_line "$REPO_ROOT/share/rex-pair/gemini-policy.toml"
  assert_line -- '-e'
  assert_line 'none'
  assert_line -- '--allowed-mcp-server-names'
  assert_line 'rex-pair-none'
  assert_line -- '-o'
  assert_line 'stream-json'
  assert_line -- '--include-directories'
  assert_line "$(run_dir rev-gm-argv01)"
  refute_line 'plan'
  refute_line -- '-y'
  refute_line -- '--skip-trust'
  refute_line -- '--sandbox'
  refute_output --partial 'yolo'
}

@test "gemini: runs untrusted, without a browser login, in a clean home owned by the run" {
  gem_env
  GEMINI_CLI_TRUST_WORKSPACE=true GEMINI_CLI_SYSTEM_SETTINGS_PATH=/tmp/x.json cr_start rev-gm-env001
  assert_success
  assert_equal "$(env_of_call 1 GEMINI_RESTRICTED_MODE)" true
  assert_equal "$(env_of_call 1 NO_BROWSER)" 1
  assert_equal "$(env_of_call 1 GEMINI_CLI_HOME)" "$(run_dir rev-gm-env001)/gemini-home"
  assert_equal "$(env_of_call 1 GEMINI_CLI_TRUST_WORKSPACE)" '<unset>'
  assert_equal "$(env_of_call 1 GEMINI_CLI_SYSTEM_SETTINGS_PATH)" '<unset>'
  settings="$(run_dir rev-gm-env001)/gemini-home/.gemini/settings.json"
  assert_equal "$(jq -r .security.folderTrust.enabled "$settings")" false
  assert_equal "$(jq -r .hooksConfig.enabled "$settings")" false
  assert_equal "$(jq -r .skills.enabled "$settings")" false
  assert_equal "$(jq -r '.mcp.allowed | join(",")' "$settings")" rex-pair-none
}

@test "gemini: the policy denies every tool except the five that only read files" {
  policy="$REPO_ROOT/share/rex-pair/gemini-policy.toml"
  run grep -c '^\[\[rule\]\]' "$policy"
  assert_output 2
  # One deny of "*" at the lowest priority, one allow of exactly the read tools above it.
  run awk '
    /^\[\[rule\]\]/ { n++ }
    /^toolName/ { tool[n] = $0 }
    /^decision/ { dec[n] = $3 }
    /^priority/ { pri[n] = $3 }
    END { for (i = 1; i <= n; i++) print dec[i], pri[i], tool[i] }' "$policy"
  assert_line '"deny" 0 toolName = "*"'
  assert_line '"allow" 100 toolName = ["read_file", "read_many_files", "list_directory", "glob", "grep_search"]'
}

@test "gemini: round 2 resumes the session from init; the reviewer stays gemini" {
  gem_env
  MOCK_VERDICT=HOLD cr_start rev-gm-resume
  assert_success
  assert_equal "$(status_of rev-gm-resume verdict round-1)" HOLD
  assert_equal "$(jq -r .session "$(run_dir rev-gm-resume)/run.json")" sess-gem-1

  MOCK_VERDICT=SHIP REX_PAIR_REVIEWER=codex cr_round rev-gm-resume
  assert_success
  run args_of_call 2
  assert_line -- '--resume'
  assert_line 'sess-gem-1'
  assert_equal "$(status_of rev-gm-resume reviewer round-2)" gemini
  cr_check
  assert_success
}

@test "gemini: the review is the answer after the last tool call, joined from its deltas" {
  gem_env
  cr_start rev-gm-final1
  assert_success
  run cat "$(run_dir rev-gm-final1)/round-1.review.md"
  assert_output --partial 'Mock gemini review (resume=no).'
  assert_output --partial '1. High: something to fix.'
  refute_output --partial 'Preamble'
  assert_equal "$(status_of rev-gm-final1 verdict round-1)" SHIP
}

@test "gemini: an error result is surfaced in the status and the gate message" {
  gem_env
  MOCK_RESULT_ERROR='Quota exceeded for this API key' cr_start rev-gm-error1
  assert_failure
  assert_equal "$(status_of rev-gm-error1 outcome round-1)" failed
  assert_equal "$(status_of rev-gm-error1 error round-1)" 'Quota exceeded for this API key'
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'Quota exceeded'
}

@test "gemini: an error result with exit 0 and no message never opens the gate" {
  gem_env
  MOCK_RESULT_ERROR_NOMSG=1 cr_start rev-gm-error2
  assert_failure
  assert_equal "$(status_of rev-gm-error2 outcome round-1)" invalid
  assert_equal "$(status_of rev-gm-error2 error round-1)" 'gemini ended with an error (no message)'
  assert [ ! -e "$(run_dir rev-gm-error2)/round-1.review.md" ]
  cr_check
  assert_equal "$status" 2
}

@test "gemini: a non-JSON line on stdout doesn't break parsing" {
  gem_env
  MOCK_JUNK_LINE='Opening authentication page in your browser. Do you want to continue? [Y/n]:' \
    MOCK_SESSION=sess-gem-junk cr_start rev-gm-junk01
  assert_success
  assert_equal "$(jq -r .session "$(run_dir rev-gm-junk01)/run.json")" sess-gem-junk
  assert_equal "$(status_of rev-gm-junk01 verdict round-1)" SHIP

  other="$PLANS/other.md"
  cp "$PLAN" "$other"
  MOCK_JUNK_LINE='not json' MOCK_RESULT_ERROR='boom' cr_start rev-gm-junk02 "$other"
  assert_failure
  run jq -r .error "$(plan_dir "$other")/runs/rev-gm-junk02/round-1.status.json"
  assert_output boom
}

@test "live view: events after a non-JSON line still show (every reviewer)" {
  gem_env
  MOCK_JUNK_LINE='not json' cr_start rev-gm-view01
  assert_success
  assert_output --partial 'gemini session sess-gem-1'
  assert_output --partial 'something to fix' # from a delta that comes after the junk line
}

@test "gemini: REX_PAIR_GEMINI_MODEL picks the model" {
  gem_env
  REX_PAIR_GEMINI_MODEL=gemini-3-pro cr_start rev-gm-model1
  run args_of_call 1
  assert_line -- '-m'
  assert_line 'gemini-3-pro'
}

@test "gemini: the prompt says it can't run the tests" {
  gem_env
  cr_start rev-gm-note01
  run tail -n 1 "$(run_dir rev-gm-note01)/round-1.prompt.txt"
  assert_output --partial 'cannot run the tests'
}
