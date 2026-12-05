# shellcheck shell=sh disable=SC2154 # r= is written by the installer above this template
# Claude Code hook for ExitPlanMode, installed by `rex-pair install`: PreToolUse (the gate),
# and PermissionRequest with "approve" (greenlight's unattended plan approval).
# (The installer writes the shebang and r=<path to rex-pair> above this line.)
# Does nothing unless REX_PAIR=1; then ExitPlanMode needs the reviewer's SHIP for the
# plan's exact text (or 4 completed rounds, or a skip). rex-pair makes the decision.
# With "approve" (the PermissionRequest hook), it only ever approves or stays silent: a
# broken install never approves and never blocks; blocking is the PreToolUse gate's job.
[ "${REX_PAIR:-}" = "1" ] || exit 0
if [ "${1:-}" = approve ]; then
  [ -x "$r" ] || exit 0
  exec "$r" approve-hook
fi
if [ ! -x "$r" ]; then
  echo "rex-pair review is on, but $r is missing. Reinstall rex-pair, or restart Claude without REX_PAIR=1." >&2
  exit 2
fi
exec "$r" check-hook
