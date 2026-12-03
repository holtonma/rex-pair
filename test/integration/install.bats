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
  run grep -c '^## Codex plan review' "$CLAUDE_MD"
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
  run cat "$SETTINGS.bak-codex-review"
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

@test "the hook shim fails closed when the gate is on but the tool is missing" {
  cr_install
  hook="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$SETTINGS")"
  run env "$CR_ENV_ON=1" "$hook" <<<'{}'
  assert_equal "$status" 2
  assert_output --partial 'missing'
}
