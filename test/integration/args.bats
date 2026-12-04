#!/usr/bin/env bats
# Input validation: plan paths and review IDs are checked before anything runs.

load '../helpers'
load '../lib/cr'

setup() { cr_setup; }

@test "a review ID must be 8-64 characters from a-z, 0-9 and -" {
  for bad in short UPPERCASE-id 'has space x' 'semi;colon1' '../escape-x' "$(printf 'a%.0s' {1..65})"; do
    cr_start "$bad"
    assert_equal "$status" 2
    assert_output --partial 'review ID must be'
  done
  cr_start "$(printf 'a%.0s' {1..64})"
  assert_success
}

@test "the plan must be a .md file" {
  printf 'x\n' >"$PLANS/plan.txt"
  cr_start rev-args-001 "$PLANS/plan.txt"
  assert_equal "$status" 2
  assert_output --partial '.md'
}

@test "the plan must not be a symlink" {
  ln -s "$PLAN" "$PLANS/link.md"
  cr_start rev-args-002 "$PLANS/link.md"
  assert_equal "$status" 2
  assert_output --partial 'symlink'
}

@test "the plan must be inside the plans folder" {
  printf 'x\n' >"$BATS_TEST_TMPDIR/outside.md"
  cr_start rev-args-003 "$BATS_TEST_TMPDIR/outside.md"
  assert_equal "$status" 2
  assert_output --partial 'must be inside'
}

@test "a frozen review copy can't be reviewed as a plan" {
  cr_start rev-args-004
  cr_start rev-args-005 "$(run_dir rev-args-004)/round-1.plan.md"
  assert_equal "$status" 2
  assert_output --partial 'review copy'
}

@test "a plan path with spaces and a single quote works" {
  odd="$PLANS/it's a plan.md"
  cp "$PLAN" "$odd"
  cr_start rev-args-006 "$odd"
  assert_success
  cr_check "$odd"
  assert_success
}

@test "unknown options are refused" {
  run "$CR" --bogus
  assert_equal "$status" 2
  assert_output --partial 'unknown command'
}

@test "a reviewer without the needed flags is refused before anything runs" {
  MOCK_HELP_MISSING=--json cr_start rev-args-007
  assert_equal "$status" 2
  assert_output --partial 'update'
  assert [ ! -d "$(run_dir rev-args-007)" ]
}

@test "a missing reviewer CLI is refused" {
  REX_PAIR_CODEX_BIN="$BATS_TEST_TMPDIR/no-such-codex" cr_start rev-args-008
  assert_equal "$status" 2
  assert_output --partial 'not on PATH'
}

@test "the version is a -dev version or has its own CHANGELOG heading" {
  run "$REPO_ROOT/bin/rex-pair" --version
  assert_success
  v="${output#rex-pair }"
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-dev)?$ ]] || fail "not a version: '$v'"
  case "$v" in *-dev) return 0 ;; esac
  run grep -Fc "## [$v] - " "$REPO_ROOT/CHANGELOG.md"
  assert_output 1
}
