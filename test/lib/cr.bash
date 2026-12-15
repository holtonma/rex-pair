# Test driver: the one place that knows how to invoke the review tool under test.
#
# The behavior tests (gate, rounds, install, args) call only these functions. They were
# written against codex-review v5 (git history: legacy/codex-review) and now drive
# `rex-pair` through this file; the assertions carried over unchanged except where the
# plan deliberately changed behavior (stale locks fail closed, diff base, names).

# Variables here are read by the .bats files that load this driver.
# shellcheck disable=SC2034

CR="$REPO_ROOT/bin/rex-pair"
CR_REVIEWS=rex-pair-reviews # review data folder under the plans root
CR_ENV_ON=REX_PAIR          # the variable that switches the gate on
CR_ENV_REPO=REX_PAIR_REPO
CR_ENV_TIMEOUT=REX_PAIR_TIMEOUT
CR_ENV_BIN=REX_PAIR_CODEX_BIN
CR_SESSION_FIELD=session # where run.json and status.json keep the reviewer session

# A private world for one test: HOME, plans root, a git repo for the reviewer to read,
# a plan, and the mock reviewer. Nothing from the developer's environment leaks in.
cr_setup() {
  use_temp_home
  unset CODEX_REVIEW CODEX_REVIEW_SESSION CODEX_REVIEW_PANE CODEX_REVIEW_REPO \
    CODEX_REVIEW_PLANS CODEX_REVIEW_INSTRUCTIONS CODEX_REVIEW_TIMEOUT CODEX_REVIEW_CODEX \
    REX_PAIR REX_PAIR_SESSION REX_PAIR_PANE REX_PAIR_REPO REX_PAIR_REVIEWER \
    REX_PAIR_GREENLIGHT REX_PAIR_FALLBACK REX_PAIR_GREENLIGHT_MAX REX_PAIR_SWITCH_REASON \
    REX_SERVER REX_BLOCK REX_SESSION \
    REX_PAIR_PLANS REX_PAIR_TIMEOUT REX_PAIR_RUBRIC REX_PAIR_CODEX_BIN REX_PAIR_CLAUDE_BIN \
    REX_PAIR_TEST_PAUSE REX_PAIR_TEST_PAUSE_DIR REX_PAIR_TEST_AGY_MODELS_WAIT REX_PAIR_NOTIFY REX_PAIR_TEST_OS REX_PAIR_TEST_NOTIFY_WAIT REX_PAIR_PROGRAM_STATUS \
    REX_PAIR_AGY_BIN REX_PAIR_AGY_MODEL REX_PAIR_AGY_EFFORT REX_PAIR_AGY_CLAUDE_MODEL REX_PAIR_AGY_CLAUDE_EFFORT \
    REX_PAIR_CODEX_MODEL REX_PAIR_CODEX_EFFORT REX_PAIR_CLAUDE_MODEL REX_PAIR_CLAUDE_EFFORT \
    REX_PAIR_LANE REX_PAIR_LANE_REPO REX_PAIR_LANE_POLL REX_PAIR_REVIEWERS REX_PAIR_TEST_LIMIT_GIVEUP CODEX_HOME CODEX_API_KEY OPENAI_API_KEY REX_PAIR_HANDOFF_IDLE \
    REX_PAIR_TEST_HANDOFF_STEP REX_PAIR_TEST_LIMIT_STEP MOCK_REX_STATUS \
    MOCK_HOPPER_SETTINGS MOCK_HOPPER_SETTINGS_EXIT MOCK_HOPPER_LANE_EXITS MOCK_HOPPER_LANE_OUT MOCK_HOPPER_STDERR

  PLANS="$BATS_TEST_TMPDIR/plans"
  mkdir -p "$PLANS"
  PLANS="$(cd -P "$PLANS" && pwd -P)" # macOS: /var -> /private/var, as the tool sees it
  PLAN="$PLANS/my-plan.md"
  printf '# Plan\n\nDo the thing.\n' >"$PLAN"

  TREPO="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$TREPO"
  TREPO="$(cd -P "$TREPO" && pwd -P)"
  git -C "$TREPO" init -q
  git -C "$TREPO" config user.name t
  git -C "$TREPO" config user.email t@example.com
  printf 'hello\n' >"$TREPO/file.txt"
  git -C "$TREPO" add file.txt
  git -C "$TREPO" commit -q -m init

  # The reviewer's scratch folders go here, where tests can see them.
  TTMP="$BATS_TEST_TMPDIR/tmp"
  mkdir -p "$TTMP"
  TTMP="$(cd -P "$TTMP" && pwd -P)"
  export TMPDIR="$TTMP"

  MOCK_LOG="$BATS_TEST_TMPDIR/mock.log"
  export MOCK_LOG
  export REX_PAIR_PLANS="$PLANS"
  export REX_PAIR_CODEX_BIN="$REPO_ROOT/test/fixtures/bin/codex"
  # Never a real reviewer CLI from PATH, whichever reviewer a test picks.
  export REX_PAIR_CLAUDE_BIN="$REPO_ROOT/test/fixtures/bin/claude"
  export REX_PAIR_AGY_BIN="$REPO_ROOT/test/fixtures/bin/agy"
  # Never a real osascript or notify-send, even in a test that turns notifications on.
  export REX_PAIR_NOTIFY_BIN="$REPO_ROOT/test/fixtures/bin/notifier"
  export REX_PAIR_REPO="$TREPO"
  # Most tests are about one reviewer: codex alone, unless the test names others.
  export REX_PAIR_REVIEWER=codex REX_PAIR_FALLBACK=none
  # Where a round would wait for a limit to reset, it ends instead. A test about the wait
  # unsets this.
  export REX_PAIR_TEST_LIMIT_GIVEUP=1 REX_PAIR_TEST_LIMIT_STEP=1
}

# Say when reviewer $1 is limited: until epoch $2 (what another session would have saved).
limited_until() {
  mkdir -p "$HOME/.local/state/rex-pair/limits"
  jq -n --argjson u "$2" --argjson s "$(date +%s)" '{why: "limit", until: $u, seen: $s}' >"$HOME/.local/state/rex-pair/limits/$1.json"
}
limit_record_of() { jq -r "$2" "$HOME/.local/state/rex-pair/limits/$1.json"; }

# ---- Invocations (each sets bats' $status and $output) ----------------------------

cr_start() { run "$CR" review --start --run "$1" -- "${2:-$PLAN}"; }
cr_round() { run "$CR" review --run "$1" -- "${2:-$PLAN}"; }
cr_diff() { run "$CR" review --diff --run "$1" "${@:3}" -- "${2:-$PLAN}"; }
cr_check() { run "$CR" check -- "${1:-$PLAN}"; }
cr_skip() { run "$CR" skip -- "${1:-$PLAN}"; }
cr_stop() { run "$CR" stop -- "${1:-$PLAN}"; }
cr_install() { run "$CR" install "$@"; }
cr_uninstall() { run "$CR" uninstall; }

# The ExitPlanMode hook: $1 is the JSON Claude Code sends on stdin.
cr_check_hook() { run "$CR" check-hook <<<"$1"; }

# Start a round in the background (for crash and concurrency tests). Sets CR_BG_PID.
# fd 3 is closed so bats doesn't wait on it.
cr_round_bg() { # start|round RUN
  local mode=()
  [[ "$1" == start ]] && mode=(--start)
  "$CR" review "${mode[@]}" --run "$2" -- "$PLAN" >"$BATS_TEST_TMPDIR/bg.out" 2>&1 3>&- &
  CR_BG_PID=$!
}

# ---- Where the tool keeps its state -------------------------------------------------

sha256() { if command -v shasum >/dev/null; then shasum -a 256 | cut -d' ' -f1; else sha256sum | cut -d' ' -f1; fi; }
plan_dir() { printf '%s/%s/%s' "$PLANS" "$CR_REVIEWS" "$(printf '%s' "${1:-$PLAN}" | sha256)"; }
run_dir() { printf '%s/runs/%s' "$(plan_dir)" "$1"; }
plan_sha() { sha256 <"${1:-$PLAN}"; }
status_of() { jq -r ".$2" "$(run_dir "$1")/$3.status.json"; } # RUN field round-N|diff-N

# A lock on the plan as if held by process $1.
fake_lock() {
  mkdir -p "$(plan_dir)"
  ln -s "$1" "$(plan_dir)/lock"
}
lock_holder() { readlink "$(plan_dir)/lock" | cut -d@ -f1; } # the holder's pid

# Write review state by hand for the gate matrix: a run with the given rounds.
# fake_round RUN N OUTCOME VERDICT [PLAN_SHA]
fake_round() {
  local rd
  rd="$(run_dir "$1")"
  mkdir -p "$rd"
  [[ -f "$rd/run.json" ]] || jq -n --arg p "$PLAN" --arg r "$TREPO" \
    '{plan: $p, repo: $r, created_at: "2026-01-01T00:00:00Z", reviewer: "codex", base: null, session: null}' >"$rd/run.json"
  printf '%s\n' "$1" >"$(plan_dir)/current"
  jq -n --argjson n "$2" --arg o "$3" --arg v "$4" --arg s "${5:-$(plan_sha)}" \
    '{round: $n, outcome: $o, verdict: (if $v == "" then null else $v end), plan_sha: $s,
      stderr_tail: "boom", runner_pid: 999999, pgid: null}' >"$rd/round-$2.status.json"
}

# Wait (bounded) for a condition instead of sleeping and hoping. wait_for SECONDS CMD...
wait_for() {
  local limit=$(($1 * 10)) i=0
  shift
  until "$@"; do
    i=$((i + 1))
    [[ "$i" -lt "$limit" ]] || return 1
    sleep 0.1
  done
}
