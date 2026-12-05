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
  assert_output --partial "Claude on the left, the codex review pane on the right"

  run rex_call new
  assert_line --index 0 new
  assert_line "$(basename "$TREPO")"
  assert_line "$TREPO"
  assert_line "REX_PAIR_REPO=$TREPO"
  assert_line REX_PAIR_REVIEWER=codex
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
  assert_line REX_PAIR_REVIEWER=claude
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

# The split argv from the last "claude" (the command, not the pane label), joined with |.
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
