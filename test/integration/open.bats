#!/usr/bin/env bats
# rex-pair open: the two-pane launcher. A mock rex records exactly what it was asked to run.
# Each test sets its own MOCK_* variables (bats runs every test in a subshell).
# shellcheck disable=SC2030,SC2031

load '../helpers'
load '../lib/cr'

setup() {
  cr_setup
  BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$BIN"
  ln -s "$REPO_ROOT/test/fixtures/bin/rex" "$BIN/rex"
  export PATH="$BIN:$PATH"
  export SHELL=/bin/zsh
}

# The argv of rex call $1 (new | split | do), one argument per line.
rex_call() {
  awk -v c="$1" '$0 == "--- rex" { getline; on = ($0 == c) } on' "$MOCK_LOG"
}

@test "open: review pane right, Claude left, with the gate env only in Claude's pane" {
  run "$CR" open "$TREPO"
  assert_success
  assert_output --partial "Claude on the left, the review pane on the right"

  run rex_call new
  assert_line --index 0 new
  assert_line "$(basename "$TREPO")"
  assert_line "$TREPO"
  assert_line "REX_PAIR_REPO=$TREPO"
  assert_line REX_PAIR_REVIEWERS=codex
  assert_line /bin/zsh
  refute_line REX_PAIR=1

  run rex_call split
  assert_line --index 0 split
  assert_line session:s1
  assert_line block:review
  assert_line --split=left
  assert_line REX_PAIR=1
  assert_line REX_PAIR_SESSION=session:s1
  assert_line REX_PAIR_PANE=block:review
  assert_line "REX_PAIR_REPO=$TREPO"
  assert_line claude

  run rex_call "do"
  assert_line session.select
  assert_line session_id=session:s1
}

@test "open: both panes drop codex-review (v5) variables even when they are set" {
  export CODEX_REVIEW=1 CODEX_REVIEW_SESSION=old CODEX_REVIEW_PANE=old CODEX_REVIEW_REPO=/old
  run "$CR" open "$TREPO"
  assert_success
  for call in new split; do
    run rex_call "$call"
    for v in CODEX_REVIEW CODEX_REVIEW_SESSION CODEX_REVIEW_PANE CODEX_REVIEW_REPO; do
      # each is removed with `env -u NAME` before the command runs
      run bash -c 'awk -v v="$1" "prev == \"-u\" && \$0 == v { found = 1 } { prev = \$0 } END { exit !found }"' _ "$v" <<<"$(rex_call "$call")"
      assert_success
    done
  done
  run grep -c 'CODEX_REVIEW=1\|=old\|=/old' "$MOCK_LOG"
  assert_output 0
}

@test "open: the review pane never inherits REX_PAIR=1" {
  export REX_PAIR=1
  run "$CR" open "$TREPO"
  assert_success
  run bash -c 'awk "prev == \"-u\" && \$0 == \"REX_PAIR\" { f = 1 } { prev = \$0 } END { exit !f }"' <<<"$(rex_call new)"
  assert_success
}

@test "open: --reviewer is passed to the review pane, and arguments after -- go to claude" {
  export REX_PAIR_CLAUDE_BIN="$REPO_ROOT/test/fixtures/bin/claude"
  run "$CR" open "$TREPO" --reviewer claude -- --model opus "two words"
  assert_success
  run rex_call new
  assert_line REX_PAIR_REVIEWERS=claude
  run bash -c 'tail -n 4' <<<"$(rex_call split)"
  assert_output $'claude\n--model\nopus\ntwo words'
}

@test "open: REX_PAIR_NOTIFY is passed on to the review pane only when it is set" {
  run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  refute_line --partial REX_PAIR_NOTIFY
  : >"$MOCK_LOG"
  REX_PAIR_NOTIFY=1 run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line REX_PAIR_NOTIFY=1
  run rex_call split
  refute_line --partial REX_PAIR_NOTIFY
}

@test "open: reviewer model and effort settings are checked and passed on to the review pane" {
  REX_PAIR_AGY_MODEL=gemini-4-neon-high REX_PAIR_CODEX_EFFORT=xhigh run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line REX_PAIR_AGY_MODEL=gemini-4-neon-high
  assert_line REX_PAIR_CODEX_EFFORT=xhigh
  refute_line --partial REX_PAIR_CLAUDE_MODEL
  run rex_call split
  refute_line --partial REX_PAIR_AGY_MODEL
  : >"$MOCK_LOG"
  REX_PAIR_CLAUDE_EFFORT=huge run "$CR" open "$TREPO"
  assert_failure
  assert_output --partial 'REX_PAIR_CLAUDE_EFFORT must be one of'
  REX_PAIR_CODEX_MODEL='-x' run "$CR" open "$TREPO"
  assert_failure
  assert_output --partial 'REX_PAIR_CODEX_MODEL must be a model name'
  run rex_call new
  assert_output '' # rex never ran
}

@test "open: agy-claude's model and effort are checked and passed on to the review pane" {
  REX_PAIR_AGY_CLAUDE_MODEL=claude-opus-5-5-high REX_PAIR_AGY_CLAUDE_EFFORT=high run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line REX_PAIR_AGY_CLAUDE_MODEL=claude-opus-5-5-high
  assert_line REX_PAIR_AGY_CLAUDE_EFFORT=high
  : >"$MOCK_LOG"
  REX_PAIR_AGY_CLAUDE_MODEL='a b' run "$CR" open "$TREPO"
  assert_failure
  assert_output --partial 'REX_PAIR_AGY_CLAUDE_MODEL must be a model name'
  run rex_call new
  assert_output '' # rex never ran
}

@test "open: defaults to the current folder" {
  cd "$TREPO"
  run "$CR" open
  assert_success
  run rex_call new
  assert_line "$TREPO"
}

@test "open: an unknown reviewer or missing reviewer CLI fails before touching rex" {
  run "$CR" open "$TREPO" --reviewer nope
  assert_failure
  assert_output --partial "unknown reviewer: nope"
  export REX_PAIR_CODEX_BIN=/nonexistent/codex
  run "$CR" open "$TREPO"
  assert_failure
  assert_output --partial "codex is not on PATH"
  assert [ ! -e "$MOCK_LOG" ]
}

@test "open: unexpected rex new output is a clear error, and no split happens" {
  export MOCK_REX_NEW_OUT='{"oops":true}'
  run "$CR" open "$TREPO"
  assert_failure
  assert_output --partial "unexpected output from rex new"
  run rex_call split
  assert_output ''
}

@test "open: a failing rex new says so" {
  export MOCK_REX_FAIL=new
  run "$CR" open "$TREPO"
  assert_failure
  assert_output --partial "rex new failed"
}

@test "open: if Rex can't switch sessions, it says how to switch by hand" {
  export MOCK_REX_FAIL="do"
  run "$CR" open "$TREPO"
  assert_success
  assert_output --partial "Switch to it in the Rex app"
}

@test "open: no rex on PATH is a clear error" {
  mkdir -p "$BATS_TEST_TMPDIR/only-jq"
  ln -s "$(command -v jq)" "$BATS_TEST_TMPDIR/only-jq/jq"
  PATH="$BATS_TEST_TMPDIR/only-jq:/usr/bin:/bin" run "$CR" open "$TREPO"
  assert_failure
  assert_output --partial "rex command is not on PATH"
}

# The split argv from the "claude" command on, joined with |.
claude_argv() { printf '%s\n' "${lines[@]}" | awk '{ a[NR] = $0 } $0 == "claude" { k = NR } END { for (i = k; i <= NR; i++) printf "%s|", a[i] }'; }

# ---- --name ---------------------------------------------------------------------------

@test "open --name: labels the Rex session and names Claude's session, before the user's args" {
  run "$CR" open "$TREPO" --name golfmajors-siteindexing -- "do the thing"
  assert_success
  assert_output --partial "Rex session golfmajors-siteindexing:"
  run rex_call new
  assert_line --index 1 golfmajors-siteindexing
  refute_line "$(basename "$TREPO")"
  run rex_call split
  assert_equal "$(claude_argv)" 'claude|--name|golfmajors-siteindexing|do the thing|'
}

@test "open --name: uppercase is lowercased in both places" {
  run "$CR" open "$TREPO" --name Golfmajors-SiteIndexing
  assert_success
  run rex_call new
  assert_line --index 1 golfmajors-siteindexing
  run rex_call split
  assert_line golfmajors-siteindexing
  refute_line Golfmajors-SiteIndexing
}

@test "open --name: bad names are refused before rex; 64 characters is fine" {
  long64="$(printf '%064d' 0 | tr 0 a)"
  for n in '' -x 'a b' a_b é "${long64}b" $'a\n' $'\na'; do
    run "$CR" open "$TREPO" --name "$n"
    assert_failure
    assert_output --partial '--name must be 1-64 characters'
  done
  run "$CR" open "$TREPO" --name
  assert_failure
  assert [ ! -e "$MOCK_LOG" ]
  run "$CR" open "$TREPO" --name "$long64"
  assert_success
}

@test "open --name: a name among the Claude args is refused; without --name it passes through" {
  for a in "--name y" "-n y" "--name=y"; do
    # shellcheck disable=SC2086
    run "$CR" open "$TREPO" --name x -- $a
    assert_failure
    assert_output --partial 'give the session name once'
  done
  assert [ ! -e "$MOCK_LOG" ]
  run "$CR" open "$TREPO" -- --name y
  assert_success
  run rex_call split
  assert_equal "$(claude_argv)" 'claude|--name|y|'
}

@test "open without --name: the folder name, and no --name for Claude" {
  run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line --index 1 "$(basename "$TREPO")"
  run rex_call split
  refute_line --name
}

# The review pane's command from the rex new argv: everything from the chip wrapper on.
pane_cmd() {
  rex_call new | awk '$0 == "/bin/sh" { on = 1 } on'
}

@test "open: no rex-pair label on Claude's pane; Claude Code's own chip names it" {
  run "$CR" open "$TREPO"
  assert_success
  run rex_call split
  refute_line --label
  refute_line --partial label
}

@test "open: the review pane starts after one program status report naming its reviewer" {
  run "$CR" open "$TREPO"
  assert_success
  run pane_cmd
  assert_line --index 0 /bin/sh
  assert_line --index 1 -c
  assert_line --index 3 rex-pair-pane
  assert_line --index 4 codex
  assert_line --index 5 /bin/zsh
  assert_line --index 6 -i
  [ "${#lines[@]}" -eq 7 ]
  # A Claude reviewer gets Claude Code's own app ID.
  : >"$MOCK_LOG"
  REX_PAIR_REVIEWER=claude run "$CR" open "$TREPO"
  assert_success
  run pane_cmd
  assert_line --index 4 claude-code
}

@test "open: the recorded wrapper prints exactly the report, then execs the shell" {
  run "$CR" open "$TREPO"
  assert_success
  argv=()
  while IFS= read -r l; do argv+=("$l"); done < <(pane_cmd)
  argv[5]=/bin/echo # the shell
  run "${argv[@]}"
  assert_success
  [ "$output" = $'\033]7501;state=idle:app=codex\033\\-i' ] || fail "got: $(printf '%q' "$output")"
}

@test "open: REX_PAIR_PROGRAM_STATUS reaches the review pane, and never skips the chip" {
  REX_PAIR_PROGRAM_STATUS=never run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line REX_PAIR_PROGRAM_STATUS=never
  refute_line rex-pair-pane
  refute_line /bin/sh
  assert_line --index "$((${#lines[@]} - 2))" /bin/zsh
  assert_line --index "$((${#lines[@]} - 1))" -i
  : >"$MOCK_LOG"
  REX_PAIR_PROGRAM_STATUS=always run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line REX_PAIR_PROGRAM_STATUS=always
  assert_line rex-pair-pane
  : >"$MOCK_LOG"
  run env -u REX_PAIR_PROGRAM_STATUS "$CR" open "$TREPO"
  assert_success
  run rex_call new
  refute_line --partial REX_PAIR_PROGRAM_STATUS
}

# The order in the review pane's environment.
pane_order() {
  run rex_call new
  printf '%s\n' "$output" | sed -n 's/^REX_PAIR_REVIEWERS=//p'
}
open_gives() { # ORDER OPEN-ARGS...; with the caller's environment
  : >"$MOCK_LOG"
  run "$CR" open "$TREPO" "${@:2}"
  assert_success
  assert_equal "$(pane_order)" "$1"
}

@test "open: the review pane gets one order, from the options and the environment" {
  unset REX_PAIR_REVIEWER REX_PAIR_FALLBACK
  open_gives agy,codex,agy-claude,claude
  assert_equal "$(rex_call new | grep -cE '^REX_PAIR_(REVIEWER|FALLBACK)=')" 0
  open_gives claude,agy --reviewers claude,agy
  open_gives claude,agy,codex,agy-claude --reviewer claude
  open_gives claude,codex --reviewer claude --fallback codex
  open_gives claude --reviewer claude --fallback none
  open_gives agy,claude --fallback claude
  # A repeat is dropped.
  open_gives codex,claude --reviewer codex --fallback codex,claude,codex
  # The older variables, as a shell profile may set them.
  export REX_PAIR_REVIEWER=agy REX_PAIR_FALLBACK=agy-claude,codex,claude
  open_gives agy,agy-claude,codex,claude
  open_gives codex,agy,agy-claude,claude --reviewer codex
  REX_PAIR_FALLBACK=none open_gives agy
  REX_PAIR_FALLBACK=none open_gives codex --reviewer codex
  REX_PAIR_REVIEWERS=claude,codex open_gives claude,codex
  REX_PAIR_REVIEWERS=claude,codex open_gives agy,claude,codex --reviewer agy
}

@test "open: a bad order is refused before rex, naming where it came from" {
  refused() { # MESSAGE OPEN-ARGS...
    run "$CR" open "$TREPO" "${@:2}"
    assert_failure
    assert_output --partial "$1"
  }
  REX_PAIR_FALLBACK=nosuch refused 'unknown reviewer: nosuch (from REX_PAIR_REVIEWER, then REX_PAIR_FALLBACK)'
  refused 'unknown reviewer: nosuch (from --reviewers)' --reviewers codex,nosuch
  refused "--fallback can't mix none with reviewers" --fallback claude,none
  for bad in 'claude,,agy' ',claude' 'claude,' 'Claude' 'claude agy'; do
    REX_PAIR_FALLBACK="$bad" refused 'REX_PAIR_FALLBACK must be reviewers separated by commas'
    refused '--reviewers must be reviewers separated by commas' --reviewers "$bad"
  done
  refused 'drop --reviewer and --fallback' --reviewers codex --reviewer claude
  # Nobody can run; or not the one asked for by name.
  REX_PAIR_CODEX_BIN=/nonexistent/codex refused 'no reviewer can run here' --reviewers codex
  REX_PAIR_CODEX_BIN=/nonexistent/codex refused "the reviewer codex can't run here: codex is not on PATH" --reviewer codex --fallback claude
  assert [ ! -e "$MOCK_LOG" ]
}

@test "open: a reviewer that can't run now is mentioned and kept in the order" {
  limited_until codex "$(($(date +%s) + 7200))"
  REX_PAIR_AGY_BIN=/nonexistent/agy MOCK_CLAUDE_LOGGED_IN=false open_gives agy,claude,codex --reviewers agy,claude,codex
  run env REX_PAIR_AGY_BIN=/nonexistent/agy MOCK_CLAUDE_LOGGED_IN=false "$CR" open "$TREPO" --reviewers agy,claude,codex
  assert_output --partial 'rounds skip agy for now: agy is not on PATH'
  assert_output --partial "rounds skip claude for now: not signed in: run 'claude auth login' in a Rex pane, not over SSH"
  assert_output --partial 'codex is at its usage limit until'
}

@test "open: a folder that doesn't exist is named as given, with or without --lane (#46)" {
  cr_install
  missing="$BATS_TEST_TMPDIR/no such lane"
  run "$CR" open "$missing"
  assert_failure
  assert_output --partial "no such folder: $missing"
  run "$CR" open "$missing" --greenlight --lane 1
  assert_failure
  assert_output --partial "no such folder: $missing"
  refute_output --partial 'no such folder: .'
}
