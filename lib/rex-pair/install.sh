# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# install / uninstall: the ExitPlanMode hook shim, the review rule in ~/.claude/CLAUDE.md,
# and the hook entry in ~/.claude/settings.json.
#
# Everything is computed into temporary files first, then each changed file is published
# atomically. --dry-run shows the changes as diffs and writes nothing. Entries are found
# by our own markers and hook name, so a codex-review (v5) install is never touched.

HOOK_NAME=rex-pair-gate
MD_START='<!-- >>> rex-pair >>> -->'
MD_END='<!-- <<< rex-pair <<< -->'

# The codex-review (v5) block in ~/.zshrc, which defined a `rex-pair` zsh function.
LEGACY_ZSH_START='# >>> codex-review >>>'
LEGACY_ZSH_END='# <<< codex-review <<<'

install_paths() {
  CLAUDE_DIR="$HOME/.claude"
  HOOK="$CLAUDE_DIR/hooks/$HOOK_NAME.sh"
  SETTINGS="$CLAUDE_DIR/settings.json"
  CLAUDE_MD="$CLAUDE_DIR/CLAUDE.md"
  ZSHRC="${ZDOTDIR:-$HOME}/.zshrc"
}

# The file a path finally names, so writing it keeps a symlinked dotfile a symlink. Sets
# REAL_FILE (not printed: die must end the whole install, not a subshell).
REAL_FILE=""
real_file() {
  local p="$1" t i=0
  while [ -L "$p" ]; do
    i=$((i + 1))
    [ "$i" -le 40 ] || die "too many symlinks (a loop?) at $1; nothing was changed."
    t="$(readlink "$p")"
    case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
  done
  REAL_FILE="$p"
}

# Print file $1 without the marked block ($2 .. $3).
without_block() {
  [ -f "$1" ] || return 0
  awk -v s="$2" -v e="$3" '$0 == s { skip = 1; next } $0 == e { skip = 0; next } !skip' "$1"
}

hook_text() {
  printf '#!/bin/sh\n'
  printf 'r=%s\n' "$(sh_quote "$REX_PAIR_SELF")"
  cat "$SHARE_DIR/gate-hook.sh"
}

rule_text() {
  local t
  t="$(cat "$SHARE_DIR/claude-rule.md")"
  replace_all "$t" '@REX_PAIR@' "$(sh_quote "$REX_PAIR_SELF")"
  printf '\n'
}

# settings.json with exactly one ExitPlanMode entry running our hook; everything else kept.
settings_with_hook() {
  jq --arg cmd "$HOOK" --arg acmd "$(sh_quote "$HOOK") approve" --arg name "$HOOK_NAME" '
    def ours: ((.hooks // []) | map(.command // "") | any(contains($name)));
    .hooks.PreToolUse = ((.hooks.PreToolUse // []) | map(select(ours | not))
      + [{matcher: "ExitPlanMode", hooks: [{type: "command", command: $cmd, timeout: 10}]}])
    | .hooks.PermissionRequest = ((.hooks.PermissionRequest // []) | map(select(ours | not))
      + [{matcher: "ExitPlanMode|EnterPlanMode", hooks: [{type: "command", command: $acmd, timeout: 10}]}])' \
    "$1"
}

# Greenlight's plan-approval entry (PermissionRequest) is there.
settings_has_approve_hook() {
  jq -e --arg name "$HOOK_NAME" \
    '[.hooks.PermissionRequest[]?.hooks[]?.command // "" | select(contains($name))] | length > 0' "$1" >/dev/null 2>&1
}

# ~/.zshrc without the old rex-pair() function (and its comment) inside the codex-review
# block. Everything else, including the rest of that block, stays as it is.
zshrc_without_legacy_fn() {
  awk -v s="$LEGACY_ZSH_START" -v e="$LEGACY_ZSH_END" '
    $0 == s { inb = 1 } $0 == e { inb = 0 }
    inb && infn { if ($0 == "}") infn = 0; next }
    inb && /^rex-pair\(\) \{$/ { infn = 1; next }
    inb && /^# rex-pair \[REPO\]/ { next }
    { print }' "$1"
}
has_legacy_zsh_fn() { [ -f "$1" ] && ! cmp -s "$1" <(zshrc_without_legacy_fn "$1"); }

# Any rex-pair entry, in either event: an earlier install, so its backup is kept.
settings_has_hook() {
  jq -e --arg name "$HOOK_NAME" \
    '[(.hooks.PreToolUse[]?, .hooks.PermissionRequest[]?) | .hooks[]?.command // "" | select(contains($name))] | length > 0' "$1" >/dev/null 2>&1
}

# The gate itself (PreToolUse) is there.
settings_has_gate_hook() {
  jq -e --arg name "$HOOK_NAME" \
    '[.hooks.PreToolUse[]?.hooks[]?.command // "" | select(contains($name))] | length > 0' "$1" >/dev/null 2>&1
}

settings_without_hook() {
  jq --arg name "$HOOK_NAME" '
    def ours: ((.hooks // []) | map(.command // "") | any(contains($name)));
    def drop($ev):
      if .hooks[$ev] then
        .hooks[$ev] |= map(select(ours | not))
        | if (.hooks[$ev] | length) == 0 then del(.hooks[$ev]) else . end
      else . end;
    if .hooks then
      drop("PreToolUse") | drop("PermissionRequest")
      | if (.hooks | length) == 0 then del(.hooks) else . end
    else . end' "$1"
}

# Stage new content for file $1 from file $2; at the end, apply_staged publishes or shows
# it. Called directly, never at the end of a pipeline: STAGED must change in this shell.
STAGED=()
STAGE_DIR=""
stage() {
  local f="$1" s
  s="$STAGE_DIR/$(printf '%s' "$f" | sha_stdin)"
  cp "$2" "$s" || die "cannot stage $f"
  if [ -f "$f" ] && cmp -s "$f" "$s"; then return 0; fi
  STAGED+=("$f")
}

# Resolve every staged target, so a bad one stops before anything is written.
check_targets() {
  local f
  for f in ${STAGED[@]+"${STAGED[@]}"}; do real_file "$f"; done
}

apply_staged() { # dry-run?
  local f s
  if [ "${#STAGED[@]}" -eq 0 ]; then
    printf 'rex-pair: nothing to change.\n'
    return 0
  fi
  check_targets
  for f in "${STAGED[@]}"; do
    s="$STAGE_DIR/$(printf '%s' "$f" | sha_stdin)"
    if [ "$1" = 1 ]; then
      if [ -f "$f" ]; then
        diff -u -L "$f" -L "$f (new)" "$f" "$s"
      else
        diff -u -L /dev/null -L "$f (new)" /dev/null "$s"
      fi
    else
      mkdir -p "$(dirname "$f")"
      real_file "$f"
      publish "$REAL_FILE" <"$s"
      printf 'rex-pair: updated %s\n' "$f"
    fi
  done
}

with_stage_dir() {
  STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/rex-pair-install.XXXXXX")" || die "cannot make a temp folder."
  trap 'rm -rf "$STAGE_DIR"' EXIT
}

do_install() { # dry-run? migrate-legacy-zsh?
  local dry="${1:-0}" migrate="${2:-0}" legacy=0
  need_basics
  install_paths
  if [ -f "$SETTINGS" ]; then
    jq -e . "$SETTINGS" >/dev/null 2>&1 || die "$SETTINGS is not valid JSON; not changed."
  fi
  with_stage_dir

  hook_text >"$STAGE_DIR/hook"
  stage "$HOOK" "$STAGE_DIR/hook"
  {
    without_block "$CLAUDE_MD" "$MD_START" "$MD_END"
    printf '%s\n' "$MD_START"
    rule_text
    printf '%s\n' "$MD_END"
  } >"$STAGE_DIR/claude.md"
  stage "$CLAUDE_MD" "$STAGE_DIR/claude.md"
  if [ -f "$SETTINGS" ]; then
    settings_with_hook "$SETTINGS" >"$STAGE_DIR/settings.json"
  else
    printf '{}\n' >"$STAGE_DIR/empty.json"
    settings_with_hook "$STAGE_DIR/empty.json" >"$STAGE_DIR/settings.json"
  fi
  stage "$SETTINGS" "$STAGE_DIR/settings.json"
  if has_legacy_zsh_fn "$ZSHRC"; then
    legacy=1
    if [ "$migrate" = 1 ]; then
      zshrc_without_legacy_fn "$ZSHRC" >"$STAGE_DIR/zshrc"
      stage "$ZSHRC" "$STAGE_DIR/zshrc"
    fi
  fi

  check_targets
  # Back up the user's settings as they were before rex-pair: only while our hook isn't in
  # them yet, so reinstalling never overwrites that copy with an already-installed one.
  if [ "$dry" != 1 ] && [ -f "$SETTINGS" ] && ! settings_has_hook "$SETTINGS"; then
    cp -p "$SETTINGS" "$SETTINGS.bak-rex-pair"
  fi
  # No settings.json before rex-pair: remember that, so uninstall can remove the one we make.
  if [ "$dry" != 1 ] && [ ! -f "$SETTINGS" ]; then
    mkdir -p "$CLAUDE_DIR"
    : >"$SETTINGS.rex-pair-created"
  fi
  if [ "$dry" != 1 ] && [ -f "$CLAUDE_MD" ] && ! grep -qxF "$MD_START" "$CLAUDE_MD"; then
    cp -p "$CLAUDE_MD" "$CLAUDE_MD.bak-rex-pair"
  fi
  if [ "$dry" != 1 ] && [ "$legacy" = 1 ] && [ "$migrate" = 1 ]; then
    cp -p "$ZSHRC" "$ZSHRC.bak-rex-pair"
  fi
  apply_staged "$dry"
  [ "$dry" = 1 ] && {
    printf 'rex-pair: dry run; nothing was written.\n'
    return 0
  }
  chmod +x "$HOOK"
  printf 'rex-pair installed. The gate is on only in Claude sessions started with REX_PAIR=1.\n'
  if [ "$legacy" = 1 ] && [ "$migrate" = 1 ]; then
    printf 'Removed the old rex-pair function from %s (backup: %s.bak-rex-pair).\n' "$ZSHRC" "$ZSHRC"
    printf 'zsh shells that are already open still have it: run "unfunction rex-pair" there, or open a new shell.\n'
  elif [ "$legacy" = 1 ]; then
    printf 'Note: %s defines the old codex-review rex-pair function, which hides this command in zsh.\n' "$ZSHRC"
    printf 'Remove just that function with: %s install --migrate-legacy-zsh\n' "$(sh_quote "$REX_PAIR_SELF")"
  fi
  printf 'Check everything with: %s doctor\n' "$(sh_quote "$REX_PAIR_SELF")"
}

do_uninstall() {
  need_basics
  install_paths
  with_stage_dir
  if [ -f "$CLAUDE_MD" ]; then
    without_block "$CLAUDE_MD" "$MD_START" "$MD_END" >"$STAGE_DIR/claude.md"
    # The same text as before install (up to the final newline awk adds): restore the
    # user's own bytes.
    if [ -f "$CLAUDE_MD.bak-rex-pair" ] &&
      [ "$(cat "$CLAUDE_MD.bak-rex-pair")" = "$(cat "$STAGE_DIR/claude.md")" ]; then
      stage "$CLAUDE_MD" "$CLAUDE_MD.bak-rex-pair"
    else
      stage "$CLAUDE_MD" "$STAGE_DIR/claude.md"
    fi
  fi
  if [ -f "$SETTINGS" ]; then
    jq -e . "$SETTINGS" >/dev/null 2>&1 || die "$SETTINGS is not valid JSON; not changed."
    settings_without_hook "$SETTINGS" >"$STAGE_DIR/settings.json"
    # If that is the same JSON as the backup install made, restore the user's own bytes
    # (formatting and key order included) rather than jq's rendering of them.
    if [ -f "$SETTINGS.bak-rex-pair" ] &&
      [ "$(jq -S . "$SETTINGS.bak-rex-pair" 2>/dev/null)" = "$(jq -S . "$STAGE_DIR/settings.json")" ]; then
      stage "$SETTINGS" "$SETTINGS.bak-rex-pair"
    else
      stage "$SETTINGS" "$STAGE_DIR/settings.json"
    fi
  fi
  apply_staged 0
  if [ -f "$SETTINGS.rex-pair-created" ]; then
    [ "$(jq -c . "$SETTINGS" 2>/dev/null)" = '{}' ] && rm -f "$SETTINGS"
    rm -f "$SETTINGS.rex-pair-created"
  fi
  rm -f "$HOOK"
  if [ -f "$CLAUDE_MD" ] && ! grep -q '[^[:space:]]' "$CLAUDE_MD"; then rm -f "$CLAUDE_MD"; fi
  printf 'rex-pair uninstalled (review history in %s/%s is kept).\n' "$PLANS_ROOT" "$REVIEWS_DIRNAME"
}
