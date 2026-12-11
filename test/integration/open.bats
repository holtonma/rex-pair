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

@test "open: REX_PAIR_FALLBACK is checked and passed on to the review pane" {
  REX_PAIR_FALLBACK=claude run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line REX_PAIR_FALLBACK=claude
  run rex_call split
  refute_line --partial REX_PAIR_FALLBACK
  # none goes through as none; empty or unset passes nothing.
  : >"$MOCK_LOG"
  REX_PAIR_FALLBACK=none run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line REX_PAIR_FALLBACK=none
  : >"$MOCK_LOG"
  REX_PAIR_FALLBACK='' run "$CR" open "$TREPO"
  run rex_call new
  refute_line --partial REX_PAIR_FALLBACK
  # A list, in order.
  : >"$MOCK_LOG"
  REX_PAIR_FALLBACK=agy,claude run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line REX_PAIR_FALLBACK=agy,claude
  # Refused, with no rex call: each refusal names the bad entry.
  : >"$MOCK_LOG"
  REX_PAIR_FALLBACK=nosuch run "$CR" open "$TREPO"
  assert_failure
  assert_output --partial 'REX_PAIR_FALLBACK names an unknown reviewer: nosuch'
  REX_PAIR_FALLBACK=claude,agy,claude run "$CR" open "$TREPO"
  assert_failure
  assert_output --partial 'REX_PAIR_FALLBACK names claude twice'
  for mixed in claude,none codex,none none,codex; do
    REX_PAIR_FALLBACK="$mixed" run "$CR" open "$TREPO"
    assert_failure
    assert_output --partial "can't mix none with reviewers"
  done
  for bad in 'claude,,agy' ',claude' 'claude,' 'a,b,c,d,e,f,g,h,i' 'Claude' 'claude agy'; do
    REX_PAIR_FALLBACK="$bad" run "$CR" open "$TREPO"
    assert_failure
    assert_output --partial 'REX_PAIR_FALLBACK must be a reviewer, or up to 8'
  done
  # The profile's list, with this session's reviewer in it: left out, not refused.
  : >"$MOCK_LOG"
  REX_PAIR_FALLBACK=codex,claude run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line REX_PAIR_FALLBACK=claude
  : >"$MOCK_LOG"
  REX_PAIR_FALLBACK=codex run "$CR" open "$TREPO"
  assert_success
  run rex_call new
  assert_line REX_PAIR_FALLBACK=none
  : >"$MOCK_LOG"
  REX_PAIR_AGY_BIN=/nonexistent/agy REX_PAIR_FALLBACK=claude,agy run "$CR" open "$TREPO"
  assert_failure
  assert_output --partial "the fallback reviewer agy can't run here"
  run cat "$MOCK_LOG"
  refute_output --partial -- '--- rex'
}
