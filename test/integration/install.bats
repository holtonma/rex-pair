#!/usr/bin/env bats
# install / uninstall: edits ~/.claude/settings.json, ~/.claude/CLAUDE.md and the hook
# shim safely, idempotently, and without disturbing anything else there.

load '../helpers'
load '../lib/cr'

setup() {
  cr_setup
  SETTINGS="$HOME/.claude/settings.json"
  CLAUDE_MD="$HOME/.claude/CLAUDE.md"
  mkdir -p "$HOME/.claude"
}

gate_entries() { jq '[.hooks.PreToolUse[]? | select(.matcher == "ExitPlanMode")] | length' "$SETTINGS"; }

@test "install into an empty HOME creates the hook, rule and settings entry" {
  cr_install
  assert_success
  run gate_entries
  assert_output 1
  hook="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$SETTINGS")"
  assert [ -x "$hook" ]
  run grep -c '^## rex-pair plan review' "$CLAUDE_MD"
  assert_output 1
}

@test "install twice changes nothing the second time" {
  cr_install
  cp "$SETTINGS" "$BATS_TEST_TMPDIR/s1"
  cp "$CLAUDE_MD" "$BATS_TEST_TMPDIR/c1"
  cr_install
  assert_success
  run diff "$BATS_TEST_TMPDIR/s1" "$SETTINGS"
  assert_success
  run diff "$BATS_TEST_TMPDIR/c1" "$CLAUDE_MD"
  assert_success
}

@test "install keeps the user's other settings, hooks and CLAUDE.md text" {
  jq -n '{model: "opus", hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: "/bin/true"}]}],
          Stop: [{hooks: [{type: "command", command: "/bin/echo"}]}]}}' >"$SETTINGS"
  printf '# My rules\n\nBe kind.\n' >"$CLAUDE_MD"
  cr_install
  assert_success
  assert_equal "$(jq -r .model "$SETTINGS")" opus
  assert_equal "$(jq '[.hooks.PreToolUse[] | select(.matcher == "Bash")] | length' "$SETTINGS")" 1
  assert_equal "$(jq '.hooks.Stop | length' "$SETTINGS")" 1
  run head -n 3 "$CLAUDE_MD"
  assert_output $'# My rules\n\nBe kind.'
}

@test "install backs up settings.json first" {
  printf '{"model":"opus"}\n' >"$SETTINGS"
  cr_install
  run cat "$SETTINGS.bak-rex-pair"
  assert_output '{"model":"opus"}'
}

@test "install refuses to touch settings.json that isn't valid JSON" {
  printf '{ broken\n' >"$SETTINGS"
  cr_install
  assert_failure
  run cat "$SETTINGS"
  assert_output '{ broken'
}

@test "uninstall removes what install added and keeps the rest" {
  jq -n '{model: "opus", hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: "/bin/true"}]}]}}' >"$SETTINGS"
  printf '# My rules\n' >"$CLAUDE_MD"
  cr_install
  cr_uninstall
  assert_success
  run gate_entries
  assert_output 0
  assert_equal "$(jq -r .model "$SETTINGS")" opus
  run cat "$CLAUDE_MD"
  assert_output '# My rules'
}

@test "the installed hook shim does nothing unless the gate variable is 1" {
  cr_install
  hook="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$SETTINGS")"
  run env -u "$CR_ENV_ON" "$hook" <<<'{}'
  assert_success
  run env "$CR_ENV_ON=0" "$hook" <<<'{}'
  assert_success
}

@test "the hook shim fails closed when the gate is on but rex-pair has gone" {
  # Install from a throwaway copy, then delete the copy the shim points at.
  prefix="$BATS_TEST_TMPDIR/prefix"
  mkdir -p "$prefix"
  cp -R "$REPO_ROOT/bin" "$REPO_ROOT/lib" "$REPO_ROOT/share" "$prefix/"
  run "$prefix/bin/rex-pair" install
  assert_success
  hook="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$SETTINGS")"
  rm -rf "$prefix"
  run env "$CR_ENV_ON=1" "$hook" <<<'{}'
  assert_equal "$status" 2
  assert_output --partial 'missing'
}

# ---- rex-pair install: new guarantees ------------------------------------------------------

v5_settings() { # a settings.json with codex-review v5's gate entry and odd formatting
  cat >"$SETTINGS" <<'JSON'
{
    "model":   "opus",
    "hooks": { "PreToolUse": [ { "matcher": "ExitPlanMode",
       "hooks": [ { "type": "command", "command": "/x/.claude/hooks/codex-ship-gate.sh", "timeout": 10 } ] } ] }
}
JSON
}

@test "install --dry-run shows the changes and writes nothing" {
  v5_settings
  cp "$SETTINGS" "$BATS_TEST_TMPDIR/before"
  cr_install --dry-run
  assert_success
  assert_output --partial 'dry run'
  assert_output --partial 'rex-pair-gate'
  run cmp "$SETTINGS" "$BATS_TEST_TMPDIR/before"
  assert_success
  assert [ ! -e "$CLAUDE_MD" ]
  assert [ ! -e "$HOME/.claude/hooks/rex-pair-gate.sh" ]
  assert [ ! -e "$SETTINGS.bak-rex-pair" ]
}

@test "install leaves a codex-review v5 entry and rule alone; uninstall restores the exact bytes" {
  v5_settings
  printf '<!-- >>> codex-review >>> -->\n## Codex plan review\n<!-- <<< codex-review <<< -->\n' >"$CLAUDE_MD"
  cp "$SETTINGS" "$BATS_TEST_TMPDIR/settings.before"
  cp "$CLAUDE_MD" "$BATS_TEST_TMPDIR/claude.before"

  cr_install
  assert_success
  run jq -r '[.hooks.PreToolUse[].hooks[].command] | join(" ")' "$SETTINGS"
  assert_output --partial 'codex-ship-gate.sh'
  assert_output --partial 'rex-pair-gate.sh'
  run grep -c 'Codex plan review' "$CLAUDE_MD"
  assert_output 1

  cr_install # a second install must not replace the pre-install backup
  cr_uninstall
  assert_success
  run cmp "$SETTINGS" "$BATS_TEST_TMPDIR/settings.before"
  assert_success
  run cmp "$CLAUDE_MD" "$BATS_TEST_TMPDIR/claude.before"
  assert_success
  assert [ ! -e "$HOME/.claude/hooks/rex-pair-gate.sh" ]
}

@test "the rule and the hook use rex-pair's full path, quoted, even with spaces and quotes in it" {
  prefix="$BATS_TEST_TMPDIR/it's a prefix"
  mkdir -p "$prefix"
  cp -R "$REPO_ROOT/bin" "$REPO_ROOT/lib" "$REPO_ROOT/share" "$prefix/"
  run "$prefix/bin/rex-pair" install
  assert_success
  quoted="'$BATS_TEST_TMPDIR/it'\\''s a prefix/bin/rex-pair'"
  run grep -F "$quoted review --start --run RUN" "$CLAUDE_MD"
  assert_success
  run grep -c '@REX_PAIR@' "$CLAUDE_MD"
  assert_output 0
  # The shim really runs that rex-pair: with the gate on, it reaches check-hook.
  hook="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$SETTINGS")"
  run env "$CR_ENV_ON=1" "$hook" <<<'{}'
  assert_equal "$status" 2
  assert_output --partial "doesn't give the hook the plan path"
}

@test "install never touches ~/.zshrc" {
  printf '# mine\n' >"$HOME/.zshrc"
  cr_install
  run cat "$HOME/.zshrc"
  assert_output '# mine'
}

@test "uninstall restores a CLAUDE.md that had no final newline byte for byte" {
  printf '# My rules\nno newline at the end' >"$CLAUDE_MD"
  cp "$CLAUDE_MD" "$BATS_TEST_TMPDIR/claude.before"
  cr_install
  cr_install
  cr_uninstall
  assert_success
  run cmp "$CLAUDE_MD" "$BATS_TEST_TMPDIR/claude.before"
  assert_success
}

@test "uninstall removes a settings.json that install created, if nothing else was added" {
  rm -f "$SETTINGS"
  cr_install
  assert [ -f "$SETTINGS" ]
  cr_uninstall
  assert_success
  assert [ ! -e "$SETTINGS" ]
}

@test "uninstall keeps a settings.json that install created if the user added to it" {
  rm -f "$SETTINGS"
  cr_install
  jq '.model = "opus"' "$SETTINGS" >"$SETTINGS.new" && mv "$SETTINGS.new" "$SETTINGS"
  cr_uninstall
  assert_equal "$(jq -c . "$SETTINGS")" '{"model":"opus"}'
}
