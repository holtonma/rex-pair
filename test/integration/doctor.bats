#!/usr/bin/env bats
# rex-pair doctor: reports what's missing and how to fix it; exit 0 only when nothing failed.

load '../helpers'
load '../lib/cr'

setup() {
  cr_setup
  BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$BIN"
  ln -s "$REPO_ROOT/test/fixtures/bin/rex" "$BIN/rex"
  ln -s "$REPO_ROOT/test/fixtures/bin/claude" "$BIN/claude"
  export PATH="$BIN:$PATH"
  export REX_PAIR_CLAUDE_BIN="$BIN/claude"
}

@test "doctor: a fresh HOME fails on the missing hook and rule, and says to install" {
  run "$CR" doctor
  assert_failure 1
  assert_line --partial 'FAIL  the ExitPlanMode hook is not installed'
  assert_output --partial " install"
  assert_line --partial 'ok    reviewer codex (read-only by sandbox, except a scratch folder)'
  assert_line --partial 'ok    reviewer claude (read-only by policy)'
}

@test "doctor: after install, all good" {
  run "$CR" install
  assert_success
  run "$CR" doctor
  assert_success
  assert_output --partial 'All good'
  refute_output --partial 'FAIL'
  assert_line --partial 'ok    reviewer agy (read-only by policy)'
  refute_output --partial 'gemini'
}

@test "doctor: a hook installed by another rex-pair (other path) is reported" {
  run "$CR" install
  sed -i.orig 's|^r=.*|r=/somewhere/else/rex-pair|' "$HOME/.claude/hooks/rex-pair-gate.sh"
  run "$CR" doctor
  assert_failure
  assert_line --partial 'FAIL  the hook'
}

@test "doctor: a stale rule in CLAUDE.md is reported" {
  run "$CR" install
  sed -i.orig 's|^## rex-pair plan review$|## rex-pair plan review (old)|' "$HOME/.claude/CLAUDE.md"
  run "$CR" doctor
  assert_failure
  assert_line --partial 'review rule'
  assert_line --partial 'out of date'
}

@test "doctor: one missing reviewer is a warning; none at all is a failure" {
  run "$CR" install
  export REX_PAIR_CLAUDE_BIN=/nonexistent/claude
  run "$CR" doctor
  assert_success
  assert_line --partial 'warn  reviewer claude'
  export REX_PAIR_CODEX_BIN=/nonexistent/codex REX_PAIR_AGY_BIN=/nonexistent/agy
  run "$CR" doctor
  assert_failure
  assert_line --partial 'FAIL  no reviewer CLI works'
}

@test "doctor: lists agy-claude, and warns when agy doesn't list its model" {
  run "$CR" install
  run "$CR" doctor
  assert_success
  assert_line --partial 'ok    reviewer agy-claude (read-only by policy)'
  MOCK_MODELS=gemini-4-neon-medium run "$CR" doctor
  assert_success
  assert_line --partial "warn  reviewer agy-claude: REX_PAIR_AGY_CLAUDE_MODEL is claude-opus-5-5-medium, which agy doesn't list"
  assert_line --partial 'ok    reviewer agy (read-only by policy)'
}

@test "doctor: the old codex-review zsh function shadowing rex-pair is a failure" {
  command -v zsh >/dev/null || skip "no zsh"
  run "$CR" install
  cp "$REPO_ROOT/test/fixtures/zshrc-v5" "$HOME/.zshrc"
  ZDOTDIR="$HOME" run "$CR" doctor
  assert_failure
  assert_line --partial 'FAIL  rex-pair is a zsh function'
  assert_output --partial 'install --migrate-legacy-zsh'
}
