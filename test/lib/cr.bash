# Test driver: the one place that knows how to invoke the review tool under test.
#
# The behavior tests (gate, rounds, install, args) call only these functions, so the
# same assertions pin v5 (legacy/codex-review) now and the restructured `rex-pair`
# later: swapping the implementation means changing this file, not the tests.

# Variables here are read by the .bats files that load this driver.
# shellcheck disable=SC2034

CR="$REPO_ROOT/legacy/codex-review"
CR_REVIEWS=reviews     # review data folder under the plans root
CR_ENV_ON=CODEX_REVIEW # the variable that switches the gate on

# A private world for one test: HOME, plans root, a git repo for the reviewer to read,
# a plan, and the mock reviewer on PATH. Nothing from the developer's environment leaks in.
cr_setup() {
  use_temp_home
  unset CODEX_REVIEW CODEX_REVIEW_SESSION CODEX_REVIEW_PANE CODEX_REVIEW_REPO \
    CODEX_REVIEW_PLANS CODEX_REVIEW_INSTRUCTIONS CODEX_REVIEW_TIMEOUT CODEX_REVIEW_CODEX \
    REX_PAIR REX_PAIR_SESSION REX_PAIR_PANE REX_PAIR_REPO REX_PAIR_REVIEWER

  PLANS="$BATS_TEST_TMPDIR/plans"
  mkdir -p "$PLANS"
  PLANS="$(cd -P "$PLANS" && pwd -P)" # macOS: /var -> /private/var, as the tool sees it
  PLAN="$PLANS/my-plan.md"
  printf '# Plan\n\nDo the thing.\n' >"$PLAN"

  TREPO="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$TREPO"
  TREPO="$(cd -P "$TREPO" && pwd -P)"
  git -C "$TREPO" init -q
  printf 'hello\n' >"$TREPO/file.txt"
  git -C "$TREPO" add file.txt
  git -C "$TREPO" -c user.name=t -c user.email=t@example.com commit -q -m init

  MOCK_LOG="$BATS_TEST_TMPDIR/mock.log"
  export MOCK_LOG
  export CODEX_REVIEW_PLANS="$PLANS"
  export CODEX_REVIEW_CODEX="$REPO_ROOT/test/fixtures/bin/codex"
  export CODEX_REVIEW_REPO="$TREPO"
}

# ---- Invocations (each sets bats' $status and $output) ----------------------------

cr_start() { run "$CR" --start --run "$1" -- "${2:-$PLAN}"; }
cr_round() { run "$CR" --run "$1" -- "${2:-$PLAN}"; }
cr_diff() { run "$CR" --diff --run "$1" -- "${2:-$PLAN}"; }
cr_check() { run "$CR" --check -- "${1:-$PLAN}"; }
cr_skip() { run "$CR" --skip -- "${1:-$PLAN}"; }
cr_stop() { run "$CR" --stop -- "${1:-$PLAN}"; }
cr_install() { run "$CR" --install; }
cr_uninstall() { run "$CR" --uninstall; }

# The ExitPlanMode hook: $1 is the JSON Claude Code sends on stdin.
cr_check_hook() { run "$CR" --check-hook <<<"$1"; }

# Start a round in the background (for crash and concurrency tests). Prints nothing;
# sets CR_BG_PID. fd 3 is closed so bats doesn't wait on it.
cr_round_bg() { # start|round RUN
  local mode=()
  [[ "$1" == start ]] && mode=(--start)
  "$CR" "${mode[@]}" --run "$2" -- "$PLAN" >"$BATS_TEST_TMPDIR/bg.out" 2>&1 3>&- &
  CR_BG_PID=$!
}

# ---- Where the tool keeps its state -------------------------------------------------

sha256() { if command -v shasum >/dev/null; then shasum -a 256 | cut -d' ' -f1; else sha256sum | cut -d' ' -f1; fi; }
plan_dir() { printf '%s/%s/%s' "$PLANS" "$CR_REVIEWS" "$(printf '%s' "${1:-$PLAN}" | sha256)"; }
run_dir() { printf '%s/runs/%s' "$(plan_dir)" "$1"; }
plan_sha() { sha256 <"${1:-$PLAN}"; }
status_of() { jq -r ".$2" "$(run_dir "$1")/$3.status.json"; } # RUN field round-N|diff-N

# Write review state by hand for the gate matrix: a run with the given rounds.
# fake_round RUN N OUTCOME VERDICT [PLAN_SHA]
fake_round() {
  local rd
  rd="$(run_dir "$1")"
  mkdir -p "$rd"
  [[ -f "$rd/run.json" ]] || jq -n --arg p "$PLAN" --arg r "$TREPO" \
    '{plan: $p, repo: $r, created_at: "2026-01-01T00:00:00Z", codex_session: null}' >"$rd/run.json"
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
