# shellcheck shell=bash disable=SC2153,SC2154
# Sourced by bin/rex-pair, which sets the globals used here (PLANS_ROOT, SHARE_DIR, ...).
# Plans and review IDs: where a plan's review state lives, and what is allowed in.
#
# Layout, per plan:  $PLANS_ROOT/rex-pair-reviews/<sha256 of the plan's real path>/
#   lock -> PID          symlink, held while starting or running a round (see proc.sh)
#   current              the current review's RUN
#   runs/RUN/run.json    plan, repo, base commit, reviewer, reviewer session
#   runs/RUN/round-N.*   plan.md (frozen copy), prompt.txt, events.jsonl, stderr.txt,
#                        review.md, status.json, launched, go, timedout
#   runs/RUN/diff-N.*    the same for audits of the implemented changes, plus diff-N.patch
#   runs/RUN/skip-<sha>  written by `skip`
#   skip-<sha>           written by `skip` while no review exists; removed by review --start

REVIEWS_DIRNAME=rex-pair-reviews
LEGACY_REVIEWS_DIRNAME=reviews # codex-review v5, which can be installed alongside

# Resolve and check a plan path. Sets REAL (the plan's real path) and PLANDIR.
resolve_plan() {
  local p="$1" dir root base
  [ -n "$p" ] || die "no plan given."
  [ -L "$p" ] && die "the plan is a symlink; give the real file: $p"
  [ -f "$p" ] || die "no such plan file: $p"
  case "$p" in *.md) ;; *) die "the plan must be a .md file: $p" ;; esac
  root="$(cd -P "$PLANS_ROOT" 2>/dev/null && pwd -P)" || die "no plans folder: $PLANS_ROOT"
  dir="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)" || die "cannot read the plan's folder: $p"
  base="$(basename "$p")"
  case "$dir/" in
    "$root/$REVIEWS_DIRNAME"/* | "$root/$LEGACY_REVIEWS_DIRNAME"/*)
      die "that is a review copy, not a plan: $p"
      ;;
    "$root"/*) ;;
    *) die "the plan must be inside $PLANS_ROOT: $p" ;;
  esac
  REAL="$dir/$base"
  PLANDIR="$root/$REVIEWS_DIRNAME/$(printf '%s' "$REAL" | sha_stdin)"
}

valid_run() {
  printf '%s' "$1" | grep -Eq '^[a-z0-9-]{8,64}$' ||
    die "review ID must be 8-64 characters from a-z, 0-9 and -: $1"
}

current_run() { [ -f "$PLANDIR/current" ] && head -n 1 "$PLANDIR/current"; }

# The command a user (or Claude) should type, with this plan's path quoted for the shell.
cmd_for() { # SUBCOMMAND-AND-OPTIONS...
  printf '%s %s -- %s' "$(sh_quote "$REX_PAIR_SELF")" "$*" "$(sh_quote "$REAL")"
}
