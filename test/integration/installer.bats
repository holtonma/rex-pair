#!/usr/bin/env bats
# ./install.sh: copies the tool into PREFIX, links PREFIX/bin/rex-pair, runs rex-pair install.

load '../helpers'

setup() {
  use_temp_home
  PREFIX_DIR="$BATS_TEST_TMPDIR/prefix"
  unset PREFIX
}

@test "install.sh installs a working copy, linked from PREFIX/bin, and sets up Claude Code" {
  run "$REPO_ROOT/install.sh" --prefix "$PREFIX_DIR"
  assert_success
  assert [ -L "$PREFIX_DIR/bin/rex-pair" ]
  assert [ -x "$PREFIX_DIR/lib/rex-pair/bin/rex-pair" ]
  run "$PREFIX_DIR/bin/rex-pair" --version
  assert_success
  # The hook and rule use the stable link, not the checkout or the copy.
  run grep -c "^r='$PREFIX_DIR/bin/rex-pair'$" "$HOME/.claude/hooks/rex-pair-gate.sh"
  assert_output 1
  run grep -c "$REPO_ROOT" "$HOME/.claude/CLAUDE.md"
  assert_output 0
}

@test "install.sh: the copy works after the checkout is gone" {
  src="$BATS_TEST_TMPDIR/src"
  mkdir -p "$src"
  cp -R "$REPO_ROOT/bin" "$REPO_ROOT/lib" "$REPO_ROOT/share" "$REPO_ROOT/install.sh" "$src/"
  run "$src/install.sh" --prefix "$PREFIX_DIR"
  assert_success
  rm -rf "$src"
  run "$PREFIX_DIR/bin/rex-pair" --help
  assert_success
  assert_output --partial 'rex-pair open'
}

@test "install.sh upgrades in place and leaves no temporary folders" {
  run "$REPO_ROOT/install.sh" --prefix "$PREFIX_DIR"
  printf 'stale\n' >"$PREFIX_DIR/lib/rex-pair/share/rex-pair/stale-file"
  run "$REPO_ROOT/install.sh" --prefix "$PREFIX_DIR"
  assert_success
  assert [ ! -e "$PREFIX_DIR/lib/rex-pair/share/rex-pair/stale-file" ]
  run ls "$PREFIX_DIR/lib"
  assert_output rex-pair
}

@test "install.sh never replaces a rex-pair it didn't make" {
  mkdir -p "$PREFIX_DIR/bin"
  printf '#!/bin/sh\necho mine\n' >"$PREFIX_DIR/bin/rex-pair"
  run "$REPO_ROOT/install.sh" --prefix "$PREFIX_DIR"
  assert_failure
  assert_output --partial 'not a link made by this installer'
  run cat "$PREFIX_DIR/bin/rex-pair"
  assert_output --partial 'echo mine'
}

@test "install.sh --uninstall removes the copy, the link, the hook and the rule" {
  run "$REPO_ROOT/install.sh" --prefix "$PREFIX_DIR"
  run "$REPO_ROOT/install.sh" --prefix "$PREFIX_DIR" --uninstall
  assert_success
  assert [ ! -e "$PREFIX_DIR/bin/rex-pair" ]
  assert [ ! -e "$PREFIX_DIR/lib/rex-pair" ]
  assert [ ! -e "$HOME/.claude/hooks/rex-pair-gate.sh" ]
  assert [ ! -e "$HOME/.claude/settings.json" ] # it didn't exist before install
}

@test "install.sh --migrate-legacy-zsh passes through to rex-pair install" {
  cp "$REPO_ROOT/test/fixtures/zshrc-v5" "$HOME/.zshrc"
  run "$REPO_ROOT/install.sh" --prefix "$PREFIX_DIR" --migrate-legacy-zsh
  assert_success
  run grep -c 'rex-pair()' "$HOME/.zshrc"
  assert_output 0
}

@test "install.sh rejects unknown options" {
  run "$REPO_ROOT/install.sh" --frobnicate
  assert_failure 2
}
