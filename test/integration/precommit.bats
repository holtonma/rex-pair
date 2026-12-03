#!/usr/bin/env bats
# The pre-commit hook checks what git will commit (the index), not the working tree, and
# never touches the real repository's index. Every test commits through `git commit`, so
# the hook runs with the environment git really gives it.

load '../helpers'

DIRTY="path=/Us""ers/someone/x" # a personal path, assembled so this file passes lint
CLEAN="path=~/x"

setup() {
  # A throwaway copy of this repo's files, with the real hook turned on.
  T="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$T"
  (cd "$REPO_ROOT" && git ls-files -co --exclude-standard -z | xargs -0 tar -cf - 2>/dev/null) | tar -xf - -C "$T"
  ln -s "$REPO_ROOT/.deps" "$T/.deps"
  git -C "$T" init -q
  git -C "$T" config user.name t
  git -C "$T" config user.email t@example.com
  git -C "$T" add -A
  git -C "$T" commit -q --no-verify -m base
  git -C "$T" config core.hooksPath scripts/git-hooks
  printf '%s\n' "$CLEAN" >"$T/notes.txt"
  git -C "$T" add notes.txt
  git -C "$T" commit -q --no-verify -m notes

  # The tests are about *what* gets checked, so stub the external linters to keep them
  # deterministic; the home-path check is plain grep and runs for real.
  STUBS="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$STUBS"
  for tool in shellcheck shfmt gitleaks; do printf '#!/bin/sh\nexit 0\n' >"$STUBS/$tool"; done
  chmod +x "$STUBS"/*
  export PATH="$STUBS:$PATH"
}

commit() { # commit in $T with any extra args; output in $output
  run bash -c 'cd "$1" && shift && git commit -q -m change "$@"' _ "$T" "$@"
}

head_notes() { git -C "$T" show HEAD:notes.txt; }

@test "a problem that is staged but fixed only in the working copy is refused" {
  printf '%s\n' "$DIRTY" >"$T/notes.txt"
  git -C "$T" add notes.txt
  printf '%s\n' "$CLEAN" >"$T/notes.txt"

  commit
  assert_failure
  assert_output --partial 'personal home paths found'
  run head_notes
  assert_output "$CLEAN"
}

@test "a clean staged change commits; an unstaged problem stays unstaged and uncommitted" {
  printf 'more\n' >>"$T/notes.txt"
  git -C "$T" add notes.txt
  printf '%s\n' "$DIRTY" >"$T/notes.txt"

  commit
  assert_success
  run head_notes
  assert_output "$CLEAN"$'\n'"more"
  # The working-tree change is still there and still unstaged.
  run git -C "$T" diff --name-only
  assert_output notes.txt
  run git -C "$T" diff --cached --name-only
  assert_output ''
}

@test "with GIT_DIR and GIT_WORK_TREE set explicitly, the real index is not touched" {
  printf 'more\n' >>"$T/notes.txt"
  git -C "$T" add notes.txt
  printf '%s\n' "$DIRTY" >"$T/notes.txt"

  run bash -c 'cd / && GIT_DIR="$1/.git" GIT_WORK_TREE="$1" git commit -q -m change' _ "$T"
  assert_success
  run head_notes
  assert_output "$CLEAN"$'\n'"more"
  run git -C "$T" diff --cached --name-only
  assert_output ''
  run git -C "$T" diff --name-only
  assert_output notes.txt
}

@test "git commit <path> checks the temporary index git builds from the working tree" {
  # Here the working-tree version is what gets committed, through GIT_INDEX_FILE.
  printf '%s\n' "$DIRTY" >"$T/notes.txt"

  commit notes.txt
  assert_failure
  assert_output --partial 'personal home paths found'
  run head_notes
  assert_output "$CLEAN"
}

@test "git commit <path> with a clean file commits it and leaves other unstaged work alone" {
  printf 'fine\n' >"$T/other.txt"
  git -C "$T" add other.txt
  git -C "$T" commit -q --no-verify -m other
  printf 'more\n' >>"$T/notes.txt"
  printf '%s\n' "$DIRTY" >>"$T/other.txt" # unstaged, and not part of this commit

  commit notes.txt
  assert_success
  run head_notes
  assert_output "$CLEAN"$'\n'"more"
  run git -C "$T" diff --name-only
  assert_output other.txt
}
