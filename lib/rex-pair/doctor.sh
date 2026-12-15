# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# `rex-pair doctor`: check everything rex-pair needs, say what's wrong and how to fix it.
# Exit 0 when nothing failed (warnings are fine), 1 otherwise.

DOCTOR_FAILED=0
doc_ok() { printf '  ok    %s\n' "$*"; }
doc_warn() { printf '  warn  %s\n' "$*"; }
doc_fail() {
  printf '  FAIL  %s\n' "$*"
  DOCTOR_FAILED=1
}

cmd_doctor() {
  printf 'rex-pair %s at %s\n' "$REX_PAIR_VERSION" "$REX_PAIR_SELF"

  # Tools.
  doc_ok "bash $BASH_VERSION"
  if command -v jq >/dev/null 2>&1; then doc_ok "jq ($(jq --version 2>&1))"; else doc_fail "jq is missing: brew install jq (or apt install jq)"; fi
  if command -v shasum >/dev/null 2>&1 || command -v sha256sum >/dev/null 2>&1; then
    doc_ok "sha256 (shasum or sha256sum)"
  else
    doc_fail "shasum or sha256sum is missing"
  fi
  if command -v rex >/dev/null 2>&1; then doc_ok "rex ($(command -v rex))"; else doc_fail "rex is not on PATH: install Rex from https://www.superlogical.com/rex"; fi
  if command -v claude >/dev/null 2>&1; then doc_ok "claude ($(command -v claude))"; else doc_fail "claude (Claude Code) is not on PATH"; fi
  command -v jq >/dev/null 2>&1 || {
    printf 'Fix the failures above, then run doctor again.\n'
    return 1
  }

  # Reviewers: each is optional, but at least one on the order must work. The same state as
  # every round, `open` and `rex-pair reviewers` use.
  local f name ro usable="," order ok=0
  for f in "$LIB_DIR"/reviewers/*.sh; do
    name="$(basename "$f" .sh)"
    reviewer_state "$name"
    case "$RS" in
      ready)
        ro="$( (load_reviewer "$name" && printf '%s%s' "$REVIEWER_READONLY" "${REVIEWER_SCRATCH:+, except a scratch folder}") 2>/dev/null)"
        doc_ok "reviewer $name (read-only by $ro)"
        usable="$usable$name,"
        ;;
      limit)
        doc_warn "reviewer $name: usage limit until $(local_clock "$RS_UNTIL"); rounds skip it until then"
        usable="$usable$name,"
        ;;
      error)
        doc_warn "reviewer $name: $RS_WHY"
        usable="$usable$name,"
        ;;
      *) doc_warn "reviewer $name: $RS_WHY" ;;
    esac
  done
  if order="$( (reviewer_order && printf '%s' "$ORDER") 2>&1)"; then
    reviewer_order
    for name in ${ORDER//,/ }; do
      case "$usable" in *",$name,"*) ok=1 ;; esac
    done
    if [ "$ok" = 1 ]; then
      doc_ok "reviewer order: $(order_words "$ORDER") (from $ORDER_SRC)"
    else
      doc_fail "no reviewer CLI works for the order $(order_words "$ORDER") (from $ORDER_SRC); install and sign in to Codex, Claude Code or the Antigravity CLI (agy)"
    fi
  else
    doc_fail "reviewer order: ${order#rex-pair: }"
  fi

  # The installed hook, settings entry and rule, and that they point at this rex-pair.
  install_paths
  local tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/rex-pair-doctor.XXXXXX")" || die "cannot make a temp file."
  if [ ! -f "$HOOK" ]; then
    doc_fail "the ExitPlanMode hook is not installed: run $(sh_quote "$REX_PAIR_SELF") install"
  else
    hook_text >"$tmp"
    if cmp -s "$HOOK" "$tmp" && [ -x "$HOOK" ]; then
      doc_ok "hook $HOOK"
    else
      doc_fail "the hook $HOOK is out of date or points at another rex-pair: run $(sh_quote "$REX_PAIR_SELF") install"
    fi
  fi
  if [ -f "$SETTINGS" ] && settings_has_gate_hook "$SETTINGS"; then
    doc_ok "settings.json runs the hook before ExitPlanMode"
  else
    doc_fail "$SETTINGS has no rex-pair hook: run $(sh_quote "$REX_PAIR_SELF") install"
  fi
  if [ -f "$SETTINGS" ] && settings_has_approve_hook "$SETTINGS"; then
    doc_ok "settings.json has greenlight's plan approval"
  else
    doc_warn "greenlight needs the plan-approval hook: run $(sh_quote "$REX_PAIR_SELF") install"
  fi
  if [ -f "$CLAUDE_MD" ] && grep -qxF "$MD_START" "$CLAUDE_MD"; then
    rule_text >"$tmp"
    if [ "$(awk -v s="$MD_START" -v e="$MD_END" '$0 == e { p = 0 } p { print } $0 == s { p = 1 }' "$CLAUDE_MD")" = "$(cat "$tmp")" ]; then
      doc_ok "the review rule in $CLAUDE_MD"
    else
      doc_fail "the review rule in $CLAUDE_MD is out of date: run $(sh_quote "$REX_PAIR_SELF") install"
    fi
  else
    doc_fail "$CLAUDE_MD has no rex-pair rule: run $(sh_quote "$REX_PAIR_SELF") install"
  fi
  rm -f "$tmp"

  # What a bare `rex-pair` runs. Rules and panes use the full path, so this is only a warning.
  local found
  found="$(command -v rex-pair 2>/dev/null)"
  if [ -z "$found" ]; then
    doc_warn "rex-pair is not on PATH; add $(dirname "$REX_PAIR_SELF") to PATH to type just rex-pair"
  elif [ "$(cd -P "$(dirname "$found")" && pwd -P)/$(basename "$found")" != "$(cd -P "$(dirname "$REX_PAIR_SELF")" && pwd -P)/$(basename "$REX_PAIR_SELF")" ]; then
    doc_warn "rex-pair on PATH is $found, not this one"
  else
    doc_ok "rex-pair on PATH"
  fi
  # The codex-review (v5) launcher was a zsh function named rex-pair, which shadows PATH.
  # This checks a fresh interactive zsh; shells already open keep the function until
  # `unfunction rex-pair`.
  if command -v zsh >/dev/null 2>&1; then
    case "$(zsh -ic 'whence -w rex-pair' </dev/null 2>/dev/null)" in
      *function*) doc_fail "rex-pair is a zsh function (the old codex-review launcher) in new shells: run $(sh_quote "$REX_PAIR_SELF") install --migrate-legacy-zsh" ;;
      *) doc_ok "no old rex-pair zsh function (in new zsh shells)" ;;
    esac
  fi

  if [ "$DOCTOR_FAILED" = 1 ]; then
    printf 'Fix the failures above, then run doctor again.\n'
    return 1
  fi
  printf 'All good. Start a session with: %s open [REPO]\n' "$(sh_quote "$REX_PAIR_SELF")"
}
