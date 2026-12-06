#!/usr/bin/env bats
# Greenlight mode: open --greenlight, the gate needing SHIP, the PermissionRequest
# approval hook, and its install. Nothing here approves a plan without SHIP.
# shellcheck disable=SC2030,SC2031

load '../helpers'
load '../lib/cr'

bats_require_minimum_version 1.5.0

setup() {
  cr_setup
  SETTINGS="$HOME/.claude/settings.json"
  mkdir -p "$HOME/.claude"
  BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$BIN"
  ln -s "$REPO_ROOT/test/fixtures/bin/rex" "$BIN/rex"
  export PATH="$BIN:$PATH"
  export SHELL=/bin/zsh
}

rex_call() { awk -v c="$1" '$0 == "--- rex" { getline; on = ($0 == c) } on' "$MOCK_LOG"; }
hook_json() { jq -n --arg t "${2:-ExitPlanMode}" --arg p "$1" '{tool_name: $t, tool_input: {planFilePath: $p, plan: "x"}}'; }
approve() { run --separate-stderr env REX_PAIR=1 REX_PAIR_GREENLIGHT=1 "$CR" approve-hook; }
# The allow decision, carrying the input's tool_input unchanged.
assert_allow() { # TOOL-INPUT-JSON
  assert_equal "$(printf '%s' "$output" | jq -c '.hookSpecificOutput | [.hookEventName, .decision.behavior]')" '["PermissionRequest","allow"]'
  assert_equal "$(printf '%s' "$output" | jq -c '.hookSpecificOutput.decision.updatedInput')" "$(printf '%s' "$1" | jq -c .)"
}
assert_silent() {
  assert_success
  assert_output ''
  assert_equal "$stderr" ''
}

# ---- The gate --------------------------------------------------------------------------

@test "gate: in greenlight, 4 and 8 HOLD rounds still block, and say greenlight needs SHIP" {
  for n in 1 2 3 4; do fake_round r-gl "$n" ok HOLD; done
  run env REX_PAIR_GREENLIGHT=1 "$CR" check -- "$PLAN"
  assert_equal "$status" 2
  assert_output --partial 'greenlight needs'
  for n in 5 6 7 8; do fake_round r-gl "$n" ok HOLD; done
  run env REX_PAIR_GREENLIGHT=1 "$CR" check -- "$PLAN"
  assert_equal "$status" 2
  # Not greenlight: the ordinary 4-round escape is unchanged.
  cr_check
  assert_success
}

@test "gate: in greenlight, SHIP on the exact text opens; on edited text it blocks" {
  fake_round r-gl 1 ok SHIP
  run env REX_PAIR_GREENLIGHT=1 "$CR" check -- "$PLAN"
  assert_success
  printf 'edit\n' >>"$PLAN"
  run env REX_PAIR_GREENLIGHT=1 "$CR" check -- "$PLAN"
  assert_equal "$status" 2
}

# ---- approve-hook -----------------------------------------------------------------------

@test "approve-hook: approves ExitPlanMode on SHIP for the exact text, passing tool_input back" {
  fake_round r-a 1 ok SHIP
  in="$(hook_json "$PLAN")"
  approve <<<"$in"
  assert_success
  assert_allow "$(printf '%s' "$in" | jq -c .tool_input)"
}

@test "approve-hook: approves EnterPlanMode in greenlight" {
  approve <<<'{"tool_name":"EnterPlanMode","tool_input":{}}'
  assert_success
  assert_allow '{}'
}

@test "approve-hook: silent without greenlight, without REX_PAIR, or for another tool" {
  fake_round r-a 1 ok SHIP
  run --separate-stderr env REX_PAIR=1 "$CR" approve-hook <<<"$(hook_json "$PLAN")"
  assert_silent
  run --separate-stderr env REX_PAIR_GREENLIGHT=1 "$CR" approve-hook <<<"$(hook_json "$PLAN")"
  assert_silent
  run --separate-stderr env REX_PAIR=1 REX_PAIR_GREENLIGHT=yes "$CR" approve-hook <<<"$(hook_json "$PLAN")"
  assert_silent
  approve <<<"$(hook_json "$PLAN" Bash)"
  assert_silent
}

@test "approve-hook: never approves without SHIP: HOLD at 4 and 8, a skip, a failed round, an edit" {
  for n in 1 2 3 4; do fake_round r-h "$n" ok HOLD; done
  approve <<<"$(hook_json "$PLAN")"
  assert_silent
  for n in 5 6 7 8; do fake_round r-h "$n" ok HOLD; done
  approve <<<"$(hook_json "$PLAN")"
  assert_silent
  # A skip opens the ordinary gate, but is never an unattended approval.
  cr_skip
  assert_success
  cr_check
  assert_success
  approve <<<"$(hook_json "$PLAN")"
  assert_silent
  # A latest round that failed, even one that printed SHIP.
  fake_round r-h 9 failed SHIP
  approve <<<"$(hook_json "$PLAN")"
  assert_silent
  # SHIP, then the plan was edited.
  fake_round r-h 10 ok SHIP
  approve <<<"$(hook_json "$PLAN")"
  assert_success
  assert_allow "$(hook_json "$PLAN" | jq -c .tool_input)"
  printf 'edit\n' >>"$PLAN"
  approve <<<"$(hook_json "$PLAN")"
  assert_silent
}

@test "approve-hook: silent on no plan path, a missing plan, no review, or bad JSON" {
  approve <<<'{"tool_name":"ExitPlanMode","tool_input":{}}'
  assert_silent
  approve <<<"$(hook_json "$PLANS/missing.md")"
  assert_silent
  approve <<<"$(hook_json "$PLAN")"
  assert_silent
  approve <<<'not json'
  assert_silent
  approve </dev/null
  assert_silent
}

# ---- install ------------------------------------------------------------------------------

approve_cmd() { jq -r '.hooks.PermissionRequest[] | select(.matcher == "ExitPlanMode|EnterPlanMode") | .hooks[0].command' "$SETTINGS"; }

@test "install: both hook entries, with the exact matchers; reinstall keeps one of each" {
  cr_install
  assert_success
  assert_equal "$(jq '[.hooks.PreToolUse[] | select(.matcher == "ExitPlanMode")] | length' "$SETTINGS")" 1
  assert_equal "$(jq '[.hooks.PermissionRequest[] | select(.matcher == "ExitPlanMode|EnterPlanMode")] | length' "$SETTINGS")" 1
  pre="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$SETTINGS")"
  assert_equal "$(approve_cmd)" "'$pre' approve"
  cr_install
  assert_equal "$(jq '.hooks.PreToolUse | length' "$SETTINGS")" 1
  assert_equal "$(jq '.hooks.PermissionRequest | length' "$SETTINGS")" 1
}

@test "install: the installed shim with approve passes EnterPlanMode and a SHIP plan to approve-hook" {
  cr_install
  cmd="$(approve_cmd)"
  run --separate-stderr env REX_PAIR=1 REX_PAIR_GREENLIGHT=1 sh -c "$cmd" <<<'{"tool_name":"EnterPlanMode","tool_input":{}}'
  assert_success
  assert_allow '{}'
  fake_round r-s 1 ok SHIP
  run --separate-stderr env REX_PAIR=1 REX_PAIR_GREENLIGHT=1 sh -c "$cmd" <<<"$(hook_json "$PLAN")"
  assert_allow "$(hook_json "$PLAN" | jq -c .tool_input)"
}

@test "install: the approve shim is silent without REX_PAIR, and with rex-pair gone" {
  prefix="$BATS_TEST_TMPDIR/prefix"
  mkdir -p "$prefix"
  cp -R "$REPO_ROOT/bin" "$REPO_ROOT/lib" "$REPO_ROOT/share" "$prefix/"
  run "$prefix/bin/rex-pair" install
  assert_success
  cmd="$(approve_cmd)"
  run --separate-stderr env -u REX_PAIR REX_PAIR_GREENLIGHT=1 sh -c "$cmd" <<<'{"tool_name":"EnterPlanMode"}'
  assert_silent
  rm -rf "$prefix"
  run --separate-stderr env REX_PAIR=1 REX_PAIR_GREENLIGHT=1 sh -c "$cmd" <<<'{"tool_name":"EnterPlanMode"}'
  assert_silent
}

@test "install: keeps the user's own PermissionRequest hooks; uninstall removes only ours" {
  jq -n '{hooks: {PermissionRequest: [{matcher: "Bash", hooks: [{type: "command", command: "/bin/true"}]}]}}' >"$SETTINGS"
  before="$(cat "$SETTINGS")"
  cr_install
  assert_equal "$(jq '.hooks.PermissionRequest | length' "$SETTINGS")" 2
  cr_uninstall
  assert_success
  assert_equal "$(jq -c . "$SETTINGS")" "$(printf '%s' "$before" | jq -c .)"
}

@test "install: settings with only our PermissionRequest entry count as installed; the backup is kept" {
  printf '{"model":"opus"}\n' >"$SETTINGS"
  cr_install
  jq 'del(.hooks.PreToolUse)' "$SETTINGS" >"$SETTINGS.t" && mv "$SETTINGS.t" "$SETTINGS"
  run "$CR" doctor
  assert_output --partial 'has no rex-pair hook'
  cr_install
  assert_success
  assert_equal "$(jq '.hooks.PreToolUse | length' "$SETTINGS")" 1
  run cat "$SETTINGS.bak-rex-pair"
  assert_output '{"model":"opus"}'
}

@test "install: upgrading a PreToolUse-only install adds approval and keeps the original backup" {
  printf '{"model":"opus"}\n' >"$SETTINGS"
  cr_install
  jq 'del(.hooks.PermissionRequest)' "$SETTINGS" >"$SETTINGS.t" && mv "$SETTINGS.t" "$SETTINGS"
  run "$CR" doctor
  assert_output --partial 'greenlight needs the plan-approval hook'
  cr_install
  assert_success
  assert_equal "$(jq '.hooks.PermissionRequest | length' "$SETTINGS")" 1
  run cat "$SETTINGS.bak-rex-pair"
  assert_output '{"model":"opus"}'
  run "$CR" doctor
  assert_output --partial "greenlight's plan approval"
}

@test "install: the rule has the greenlight section after the unchanged base rule" {
  cr_install
  md="$HOME/.claude/CLAUDE.md"
  run grep -c '^## rex-pair greenlight$' "$md"
  assert_output 1
  run grep -F 'REX_PAIR_GREENLIGHT is exactly 1' "$md"
  assert_success
  for s in 'Never merge' 'force-push' 'secrets' 'skip' 'up to 8 completed rounds' "$(sh -c 'printf %s "$1"' _ "'$REPO_ROOT/bin/rex-pair' skip")"; do
    run grep -F -- "$s" "$md"
    assert_success
  done
  run grep -F "A park while still in" "$md"
  assert_success
  # Step 8: the PR's review history comes from summary.
  run grep -F "The PR has the review history (\`'$REPO_ROOT/bin/rex-pair' summary --run RUN -- '<plan path>'\` prints it)" "$md"
  assert_success
  # The base rule, between the markers and above the greenlight heading, is exactly the
  # template's base section.
  inst="$(awk '$0 == "<!-- <<< rex-pair <<< -->" { p = 0 } p { print } $0 == "<!-- >>> rex-pair >>> -->" { p = 1 }' "$md" |
    awk '/^## rex-pair greenlight$/ { exit } { print }')"
  base="$(awk '/^## rex-pair greenlight$/ { exit } { print }' "$REPO_ROOT/share/rex-pair/claude-rule.md" |
    sed "s|@REX_PAIR@|'$REPO_ROOT/bin/rex-pair'|g")"
  assert [ -n "$base" ]
  assert_equal "$inst" "$base"
}

# ---- open --greenlight -----------------------------------------------------------------------

@test "open --greenlight: env and auto mode in Claude's pane only, and the extra line" {
  cr_install
  run "$CR" open "$TREPO" --greenlight
  assert_success
  assert_output --partial 'greenlight on (fallback claude, up to 3 issues)'
  run rex_call split
  assert_line REX_PAIR_GREENLIGHT=1
  assert_line REX_PAIR_FALLBACK=claude
  assert_line REX_PAIR_GREENLIGHT_MAX=3
  assert_line --permission-mode
  assert_line auto
  run rex_call new
  refute_output --partial GREENLIGHT
  # Only the fallback, which the review pane uses to rerun a round on a usage limit.
  assert_line REX_PAIR_FALLBACK=claude
}

@test "open --greenlight: --fallback and --max reach the env; reviewer claude defaults to codex" {
  cr_install
  run "$CR" open "$TREPO" --greenlight --reviewer claude --fallback codex --max 5
  assert_success
  run rex_call split
  assert_line REX_PAIR_FALLBACK=codex
  assert_line REX_PAIR_GREENLIGHT_MAX=5
  rm -f "$MOCK_LOG"
  # A fallback that can't run says why (here: its CLI is missing), before rex.
  REX_PAIR_AGY_BIN="$BATS_TEST_TMPDIR/no-such-agy" run "$CR" open "$TREPO" --greenlight --fallback agy
  assert_failure
  assert_output --partial 'fallback reviewer agy'
  assert_output --partial 'agy is not on PATH'
  assert [ ! -e "$MOCK_LOG" ]
  rm -f "$MOCK_LOG"
  run "$CR" open "$TREPO" --greenlight --fallback none
  assert_success
  run rex_call split
  assert_line REX_PAIR_FALLBACK=none
  rm -f "$MOCK_LOG"
  run "$CR" open "$TREPO" --greenlight --reviewer claude
  assert_success
  run rex_call split
  assert_line REX_PAIR_FALLBACK=codex
}

@test "open --greenlight: bad fallback or max is refused before rex" {
  cr_install
  for args in "--fallback codex" "--fallback nope" "--max 0" "--max 21" "--max x" "--max 007"; do
    # shellcheck disable=SC2086
    run "$CR" open "$TREPO" --greenlight $args
    assert_failure
  done
  REX_PAIR_CLAUDE_BIN=/nonexistent/claude run "$CR" open "$TREPO" --greenlight
  assert_failure
  assert_output --partial 'fallback reviewer claude'
  assert [ ! -e "$MOCK_LOG" ]
}

@test "open --greenlight: a given mode is kept; bypass flags are refused before rex" {
  cr_install
  run "$CR" open "$TREPO" --greenlight -- --permission-mode acceptEdits
  assert_success
  run rex_call split
  assert_line acceptEdits
  refute_line auto
  rm -f "$MOCK_LOG"
  for a in --dangerously-skip-permissions --allow-dangerously-skip-permissions --permission-mode=bypassPermissions; do
    run "$CR" open "$TREPO" --greenlight -- "$a"
    assert_failure
  done
  run "$CR" open "$TREPO" --greenlight -- --permission-mode bypassPermissions
  assert_failure
  assert [ ! -e "$MOCK_LOG" ]
}

@test "open --greenlight: refused without the approval hook installed" {
  run "$CR" open "$TREPO" --greenlight
  assert_failure
  assert_output --partial 'install'
  assert [ ! -e "$MOCK_LOG" ]
}

@test "open without --greenlight: no greenlight env or mode; --fallback and --max are refused" {
  run "$CR" open "$TREPO"
  assert_success
  run rex_call split
  refute_output --partial GREENLIGHT
  refute_line --permission-mode
  rm -f "$MOCK_LOG"
  run "$CR" open "$TREPO" --fallback claude
  assert_failure
  assert_output --partial 'only works with --greenlight'
  run "$CR" open "$TREPO" --max 2
  assert_failure
  assert [ ! -e "$MOCK_LOG" ]
}

# The split argv from the last "claude" (the command, not the pane label), joined with |.
claude_argv() { printf '%s\n' "${lines[@]}" | awk '{ a[NR] = $0 } $0 == "claude" { k = NR } END { for (i = k; i <= NR; i++) printf "%s|", a[i] }'; }

@test "open --greenlight --name: Claude gets both auto mode and the name" {
  cr_install
  run "$CR" open "$TREPO" --greenlight --name gl-task
  assert_success
  run rex_call split
  assert_equal "$(claude_argv)" 'claude|--permission-mode|auto|--name|gl-task|'
  run rex_call new
  assert_line --index 1 gl-task
}

@test "open: the review pane gets greenlight's fallback for usage limits, exactly" {
  cr_install
  # No --fallback: REX_PAIR_FALLBACK from the environment, checked; unset: the default.
  REX_PAIR_FALLBACK=agy,claude run "$CR" open "$TREPO" --greenlight
  assert_success
  assert_output --partial 'greenlight on (fallback agy, then claude,'
  run rex_call new
  assert_line REX_PAIR_FALLBACK=agy,claude
  # The reviewer itself, in the environment's list, is left out; an explicit --fallback
  # naming it is refused.
  : >"$MOCK_LOG"
  REX_PAIR_FALLBACK=codex,claude run "$CR" open "$TREPO" --greenlight
  assert_success
  run rex_call new
  assert_line REX_PAIR_FALLBACK=claude
  # A list naming only this reviewer leaves greenlight's default; a literal none stays none.
  : >"$MOCK_LOG"
  REX_PAIR_FALLBACK=codex run "$CR" open "$TREPO" --greenlight
  assert_success
  run rex_call new
  assert_line REX_PAIR_FALLBACK=claude
  : >"$MOCK_LOG"
  REX_PAIR_FALLBACK=none run "$CR" open "$TREPO" --greenlight
  assert_success
  run rex_call new
  assert_line REX_PAIR_FALLBACK=none
  : >"$MOCK_LOG"
  run "$CR" open "$TREPO" --greenlight --fallback claude,codex
  assert_failure
  assert_output --partial '--fallback must not name the reviewer itself (codex)'
  # The other bad lists, through --fallback too; rex never runs.
  run "$CR" open "$TREPO" --greenlight --fallback claude,claude
  assert_failure
  assert_output --partial '--fallback names claude twice'
  run "$CR" open "$TREPO" --greenlight --fallback claude,none
  assert_failure
  assert_output --partial "--fallback can't mix none with reviewers"
  for bad in 'claude,,agy' 'a,b,c,d,e,f,g,h,i' 'nosuch'; do
    run "$CR" open "$TREPO" --greenlight --fallback "$bad"
    assert_failure
    assert_output --regexp '--fallback (must be a reviewer, or up to 8|names an unknown reviewer: nosuch)'
  done
  run rex_call new
  assert_output ''
  run "$CR" open "$TREPO" --greenlight
  assert_success
  run rex_call new
  assert_line REX_PAIR_FALLBACK=claude
  # --fallback wins; none is passed on as none, whatever open's environment says.
  : >"$MOCK_LOG"
  REX_PAIR_FALLBACK=claude run "$CR" open "$TREPO" --greenlight --fallback none
  assert_success
  run rex_call new
  assert_line REX_PAIR_FALLBACK=none
  refute_line REX_PAIR_FALLBACK=claude
}

@test "install: greenlight's fallback switches the same review with --reviewer" {
  cr_install
  md="$HOME/.claude/CLAUDE.md"
  run grep -F -- "review --run RUN --reviewer <fallback> --" "$md"
  assert_success
  run grep -F -- "review --diff --run RUN --reviewer <fallback> --" "$md"
  assert_success
  # shellcheck disable=SC2016 # backticks are the text searched for
  run grep -o '`fallback:`' "$md"
  assert_equal "${#lines[@]}" 2
  run grep -F -- '--start --run NEWID' "$md"
  assert_failure
  # The chain: one switch per reviewer in the list, and the line that says it ran out, in
  # both the plan step (4) and the audit step (6).
  run grep -c 'At most one switch per reviewer in REX_PAIR_FALLBACK' "$md"
  assert_output 1
  refute grep -q 'At most one switch per issue' "$md"
  run grep -o 'fallback: none left' "$md"
  assert_equal "${#lines[@]}" 2
  run awk '/^4\. /,/^5\. /' "$md"
  assert_output --partial 'fallback: none left'
  run awk '/^6\. /,/^7\. /' "$md"
  assert_output --partial 'fallback: none left'
}

# The review pane's real command, run under bash -i with a HOME whose ~/.bashrc has the
# documented ${VAR:-default} lines; prints what the pane's shell ends up with.
pane_env() { # OPEN-ARGS...
  : >"$MOCK_LOG"
  SHELL=/bin/bash run "$CR" open "$TREPO" "$@"
  assert_success
  local argv=() l ph="$BATS_TEST_TMPDIR/pane-home"
  while IFS= read -r l; do argv+=("$l"); done < <(rex_call new | awk '$0 == "env" { on = 1 } on')
  mkdir -p "$ph"
  # shellcheck disable=SC2016 # the profile lines, as documented
  printf '%s\n' 'export REX_PAIR_REVIEWER="${REX_PAIR_REVIEWER:-agy}"' \
    'export REX_PAIR_FALLBACK="${REX_PAIR_FALLBACK:-codex,claude}"' >"$ph/.bashrc"
  # shellcheck disable=SC2016 # expanded by the pane's shell, not here
  run env -u REX_PAIR_REVIEWER -u REX_PAIR_FALLBACK HOME="$ph" "${argv[@]}" \
    <<<'printf "R=%s F=%s\n" "$REX_PAIR_REVIEWER" "$REX_PAIR_FALLBACK"'
}

@test "open: the pane's shell profile defaults never replace what open passed" {
  cr_install
  pane_env --reviewer claude --greenlight --fallback codex
  assert_line 'R=claude F=codex'
  pane_env --reviewer claude --greenlight --fallback none
  assert_line 'R=claude F=none'
  # Without greenlight and with no REX_PAIR_FALLBACK, open passes no fallback: the profile's
  # default applies (the reviewer is always passed).
  pane_env --reviewer agy
  assert_line 'R=agy F=codex,claude'
}
