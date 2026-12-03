# shellcheck shell=sh disable=SC2154 # r= is written by the installer above this template
# Claude Code PreToolUse hook for ExitPlanMode, installed by `rex-pair install`.
# (The installer writes the shebang and r=<path to rex-pair> above this line.)
# Does nothing unless REX_PAIR=1; then ExitPlanMode needs the reviewer's SHIP for the
# plan's exact text (or 4 completed rounds, or a skip). rex-pair makes the decision.
[ "${REX_PAIR:-}" = "1" ] || exit 0
if [ ! -x "$r" ]; then
  echo "rex-pair review is on, but $r is missing. Reinstall rex-pair, or restart Claude without REX_PAIR=1." >&2
  exit 2
fi
exec "$r" check-hook
