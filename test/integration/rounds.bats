#!/usr/bin/env bats
# Review rounds with a mock reviewer and real processes: what gets written, how sessions
# carry over, and how timeouts, crashes and contention are handled.

load '../helpers'
load '../lib/cr'

setup() { cr_setup; }

# If a test fails midway, don't leave a blocked mock or a background runner behind.
teardown() {
  [[ -n "${release:-}" ]] && : >"$release"
  if [[ -n "${CR_BG_PID:-}" ]] && kill -0 "$CR_BG_PID" 2>/dev/null; then
    kill "$CR_BG_PID" 2>/dev/null
    wait "$CR_BG_PID" 2>/dev/null
  fi
  return 0
}

alive() { kill -0 "$1" 2>/dev/null; }
dead() { ! kill -0 "$1" 2>/dev/null; }

# ---- The happy path ----------------------------------------------------------------------

@test "a SHIP round: outcome ok, verdict SHIP, plan_sha of the frozen copy" {
  MOCK_VERDICT=SHIP cr_start rev-ship-01
  assert_success
  rd="$(run_dir rev-ship-01)"
  assert [ -f "$rd/round-1.plan.md" ]
  assert [ -f "$rd/round-1.review.md" ]
  run cmp "$PLAN" "$rd/round-1.plan.md"
  assert_success
  assert_equal "$(status_of rev-ship-01 outcome round-1)" ok
  assert_equal "$(status_of rev-ship-01 verdict round-1)" SHIP
  assert_equal "$(status_of rev-ship-01 plan_sha round-1)" "$(plan_sha)"
  refute [ "$(status_of rev-ship-01 finished_at round-1)" = null ]
  assert_equal "$(jq -r .session "$rd/run.json")" thread-mock-1
  assert_equal "$(jq -r .repo "$rd/run.json")" "$TREPO"
  assert_equal "$(cat "$(plan_dir)/current")" rev-ship-01
}

@test "a HOLD round completes with outcome ok and verdict HOLD" {
  MOCK_VERDICT=HOLD cr_start rev-hold-01
  assert_equal "$(status_of rev-hold-01 outcome round-1)" ok
  assert_equal "$(status_of rev-hold-01 verdict round-1)" HOLD
}

@test "round 2 resumes round 1's reviewer session and lists the earlier review" {
  MOCK_VERDICT=HOLD cr_start rev-resume-1
  printf 'revised\n' >>"$PLAN"
  MOCK_VERDICT=SHIP cr_round rev-resume-1
  assert_success
  rd="$(run_dir rev-resume-1)"
  assert_equal "$(status_of rev-resume-1 verdict round-2)" SHIP
  assert_equal "$(status_of rev-resume-1 session round-2)" thread-mock-1
  run grep -c '^resume=thread-mock-1$' "$MOCK_LOG"
  assert_output 1
  run grep -F "$rd/round-1.review.md" "$rd/round-2.prompt.txt"
  assert_success
  # the gate now opens for the revised plan
  cr_check
  assert_success
}

@test "the reviewer gets the prompt on stdin" {
  cr_start rev-argv-01
  run grep '^stdin_bytes=0$' "$MOCK_LOG"
  assert_failure
  run grep '^stdin_bytes=' "$MOCK_LOG"
  assert_success
}

# ---- Codex's scratch folder -----------------------------------------------------------------

call_value() { # N KEY -> KEY's value in mock call N (the first if KEY repeats)
  awk -v n="$1" -v k="$2=" '/^--- call$/ { c++ } c == n && index($0, k) == 1 { print substr($0, length(k) + 1); exit }' "$MOCK_LOG"
}
call_args() { # N -> mock call N's argv, one per line
  awk -v n="$1" '/^--- call$/ { c++ } c == n && /^arg=/ { print substr($0, 5) }' "$MOCK_LOG"
}
scratch_left() { find "$TTMP" -maxdepth 1 -name 'rex-pair-scratch.*' | wc -l | tr -d ' '; }
load_proc() {
  # shellcheck source=../../lib/rex-pair/common.sh
  . "$REPO_ROOT/lib/rex-pair/common.sh"
  # shellcheck source=../../lib/rex-pair/proc.sh
  . "$REPO_ROOT/lib/rex-pair/proc.sh"
}

@test "codex runs in workspace-write, in a fresh scratch folder that is its cwd, TMPDIR and only writable root" {
  cr_start rev-scr-0001
  assert_success
  s1="$(call_value 1 cwd)"
  [[ "$s1" == "$TTMP"/rex-pair-scratch.* ]] || fail "cwd is not a scratch folder: $s1"
  assert_equal "$(call_value 1 env_TMPDIR)" "$s1"
  run call_args 1
  assert_line -- '-s'
  assert_line 'workspace-write'
  assert_line '--skip-git-repo-check'
  assert_line -- '-C'
  assert_line "$s1"
  assert_line 'sandbox_workspace_write.exclude_tmpdir_env_var=true'
  assert_line 'sandbox_workspace_write.exclude_slash_tmp=true'
  assert_line 'sandbox_workspace_write.network_access=false'
  assert_line "sandbox_workspace_write.writable_roots=[\"$s1\"]"
  refute_output --partial 'read-only'
  refute_output --partial 'danger'
  refute_output --partial 'bypass'
  assert_equal "$(scratch_left)" 0
  assert [ ! -e "$(run_dir rev-scr-0001)/round-1.scratch" ]

  # A resumed round gets a different folder, named as its writable root.
  MOCK_VERDICT=HOLD cr_round rev-scr-0001
  assert_success
  s2="$(call_value 2 cwd)"
  [[ "$s2" == "$TTMP"/rex-pair-scratch.* ]] || fail "resume cwd is not a scratch folder: $s2"
  [[ "$s2" != "$s1" ]] || fail "resume reused the old scratch folder"
  assert_equal "$(call_value 2 env_TMPDIR)" "$s2"
  run call_args 2
  assert_line '--skip-git-repo-check'
  assert_line 'sandbox_mode="workspace-write"'
  assert_line 'sandbox_workspace_write.exclude_tmpdir_env_var=true'
  refute_output --partial 'read-only'
  roots="$(call_args 2 | sed -n 's/^sandbox_workspace_write.writable_roots=//p')"
  assert_equal "$(jq -r 'length' <<<"$roots"):$(jq -r '.[0]' <<<"$roots")" "1:$s2"
  assert_equal "$(scratch_left)" 0
}

@test "scratch: paths with a space and a quote stay intact, and the folder is still removed" {
  odd="$BATS_TEST_TMPDIR/te mp'q"
  mkdir -p "$odd"
  odd="$(cd -P "$odd" && pwd -P)"
  TMPDIR="$odd" cr_start rev-scr-0002
  assert_success
  s="$(call_value 1 cwd)"
  [[ "$s" == "$odd"/rex-pair-scratch.* ]] || fail "cwd: $s"
  run call_args 1
  assert_line "$s"
  roots="$(call_args 1 | sed -n 's/^sandbox_workspace_write.writable_roots=//p')"
  assert_equal "$(jq -r '.[0]' <<<"$roots")" "$s"
  assert [ ! -e "$s" ]
}

@test "scratch: recorded before the reviewer starts, and gone before the final status" {
  started="$BATS_TEST_TMPDIR/started"
  release="$BATS_TEST_TMPDIR/release"
  MOCK_STARTED="$started" MOCK_RELEASE="$release" cr_round_bg start rev-scr-0003
  assert wait_for 15 test -f "$started"
  rd="$(run_dir rev-scr-0003)"
  assert [ -f "$rd/round-1.scratch" ]
  s="$(jq -r .dir "$rd/round-1.scratch")"
  assert [ -d "$s" ]
  assert_equal "$(jq -r .parent "$rd/round-1.scratch")" "$TTMP"
  : >"$release"
  wait "$CR_BG_PID"
  assert_equal "$(status_of rev-scr-0003 outcome round-1)" ok
  assert [ ! -e "$s" ]
  assert [ ! -e "$rd/round-1.scratch" ]
  assert_equal "$(jq -r '.scratch_left // "none"' "$rd/round-1.status.json")" none
}

@test "scratch: removed after a failed round, a timeout and a SIGTERM'd runner" {
  MOCK_EXIT=1 cr_start rev-scr-0004
  assert_failure
  assert_equal "$(status_of rev-scr-0004 outcome round-1)" failed
  assert_equal "$(scratch_left)" 0

  REX_PAIR_TIMEOUT=2 MOCK_SLEEP=60 cr_start rev-scr-0005
  assert_equal "$(status_of rev-scr-0005 outcome round-1)" timeout
  assert_equal "$(scratch_left)" 0

  started="$BATS_TEST_TMPDIR/started"
  MOCK_SLEEP=120 MOCK_STARTED="$started" cr_round_bg start rev-scr-0006
  assert wait_for 15 test -f "$started"
  assert_equal "$(scratch_left)" 1
  kill -TERM "$CR_BG_PID"
  wait "$CR_BG_PID" || true
  assert_equal "$(status_of rev-scr-0006 outcome round-1)" failed
  assert_equal "$(scratch_left)" 0
}

@test "scratch: stop removes it after the runner was killed with -9" {
  started="$BATS_TEST_TMPDIR/started"
  MOCK_SLEEP=120 MOCK_STARTED="$started" cr_round_bg start rev-scr-0007
  assert wait_for 15 test -f "$started"
  rd="$(run_dir rev-scr-0007)"
  assert wait_for 15 test "$(jq -r '.pgid // empty' "$rd/round-1.status.json" 2>/dev/null)" != ""
  kill -9 "$CR_BG_PID"
  assert wait_for 15 dead "$CR_BG_PID"
  assert_equal "$(scratch_left)" 1
  cr_stop
  assert_success
  assert_equal "$(status_of rev-scr-0007 outcome round-1)" abandoned
  assert_equal "$(scratch_left)" 0
  assert [ ! -e "$rd/round-1.scratch" ]
}

@test "scratch: a read-only folder inside it is still removed" {
  # A reviewer that leaves a non-empty folder without write permission behind. Only in a
  # real round (in its scratch folder), not for `--help`, which runs in the caller's folder.
  cat >"$BATS_TEST_TMPDIR/codex" <<EOF
#!/bin/bash
case "\$(pwd -P)" in
  "$TTMP"/rex-pair-scratch.*) mkdir -p ro/sub && : >ro/sub/f && chmod 500 ro/sub ro && : >"$BATS_TEST_TMPDIR/made-ro" ;;
esac
exec "$REPO_ROOT/test/fixtures/bin/codex" "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/codex"
  REX_PAIR_CODEX_BIN="$BATS_TEST_TMPDIR/codex" cr_start rev-scr-0008
  assert_success
  assert [ -e "$BATS_TEST_TMPDIR/made-ro" ] # the wrapper really made it, in the scratch folder
  assert_equal "$(scratch_left)" 0
}

@test "scratch: if it can't be removed, the record stays, the status says so, and stop retries even after a new run" {
  stub="$BATS_TEST_TMPDIR/stubbin"
  mkdir -p "$stub"
  # rm fails only on this test's scratch folders (the runner still needs it for its lock,
  # and the whole test may itself run inside a rex-pair scratch folder).
  printf '#!/bin/sh\ncase "$*" in *"%s"/rex-pair-scratch.*) exit 1 ;; esac\nexec /bin/rm "$@"\n' "$TTMP" >"$stub/rm"
  printf '#!/bin/sh\nexit 1\n' >"$stub/chmod"
  chmod +x "$stub/rm" "$stub/chmod"
  PATH="$stub:$PATH" cr_start rev-scr-0009
  assert_success
  assert_output --partial "could not remove the reviewer's scratch folder"
  rda="$(run_dir rev-scr-0009)"
  left="$(jq -r '.scratch_left // empty' "$rda/round-1.status.json")"
  [[ "$left" == "$TTMP"/rex-pair-scratch.* ]] || fail "no scratch_left: $left"
  assert [ -d "$left" ]
  assert [ -f "$rda/round-1.scratch" ]

  cr_start rev-scr-0010 # a new run B; its own folder is removed normally
  assert_success
  assert_equal "$(scratch_left)" 1

  cr_stop
  assert_success
  assert [ ! -e "$left" ]
  assert [ ! -e "$rda/round-1.scratch" ]
  assert_equal "$(scratch_left)" 0
}

@test "scratch: stop leaves an older run's folder alone while that round's runner lives" {
  load_proc
  cr_start rev-scr-0011 # the current run, finished
  assert_success
  # An older run whose round still says running, with a live runner and a scratch record.
  sleep 60 &
  live=$!
  old="$(run_dir rev-scr-old1)"
  mkdir -p "$old" "$TTMP/rex-pair-scratch.Old123"
  jq -n --arg id "$(proc_id "$live")" '{round: 1, outcome: "running", runner_id: $id, pgid: null}' \
    >"$old/round-1.status.json"
  jq -n --arg d "$TTMP/rex-pair-scratch.Old123" --arg p "$TTMP" '{dir: $d, parent: $p}' >"$old/round-1.scratch"
  cr_stop
  assert_success
  assert_output --partial 'may still be running'
  assert [ -d "$TTMP/rex-pair-scratch.Old123" ]
  kill "$live"
  wait "$live" 2>/dev/null || true
  cr_stop
  assert_success
  assert [ ! -e "$TTMP/rex-pair-scratch.Old123" ]
  assert [ ! -e "$old/round-1.scratch" ]
}

@test "scratch: if its record can't be written, the round fails, the folder goes, and no reviewer starts" {
  cr_start rev-scr-0014
  assert_success
  mkdir "$(run_dir rev-scr-0014)/round-2.scratch" # a folder where the record must go
  cr_round rev-scr-0014
  assert_failure
  assert_output --partial 'cannot record the scratch folder'
  assert_equal "$(status_of rev-scr-0014 outcome round-2)" failed
  assert_equal "$(grep -c '^--- call$' "$MOCK_LOG")" 1 # only round 1's reviewer ran
  assert_equal "$(scratch_left)" 0
}

@test "scratch: the guard leaves alone anything rex-pair didn't make" {
  load_proc
  other="$BATS_TEST_TMPDIR/other"
  mkdir -p "$other/rex-pair-scratch.AbC123" "$TTMP/not-scratch.AbC123" "$TTMP/rex-pair-scratch.AbC12" \
    "$TTMP/real" "$TTMP/x/rex-pair-scratch.Dot123"
  ln -s "$TTMP/real" "$TTMP/rex-pair-scratch.Sym123"
  pre="$BATS_TEST_TMPDIR/round-1"
  try() { # DIR PARENT: scratch_rm must refuse and keep the record
    jq -n --arg d "$1" --arg p "$2" '{dir: $d, parent: $p}' >"$pre.scratch"
    run scratch_rm "$pre"
    assert_failure
    assert [ -f "$pre.scratch" ]
  }
  try "$other/rex-pair-scratch.AbC123" "$TTMP" # its parent isn't the recorded one
  assert [ -d "$other/rex-pair-scratch.AbC123" ]
  try "$TTMP/not-scratch.AbC123" "$TTMP" # wrong name
  assert [ -d "$TTMP/not-scratch.AbC123" ]
  try "$TTMP/rex-pair-scratch.AbC12" "$TTMP" # 5 characters, not 6
  assert [ -d "$TTMP/rex-pair-scratch.AbC12" ]
  try "$TTMP/x/../x/rex-pair-scratch.Dot123" "$TTMP/x" # has ..
  assert [ -d "$TTMP/x/rex-pair-scratch.Dot123" ]
  try "$TTMP/rex-pair-scratch.Sym123" "$TTMP" # a symlink
  assert [ -L "$TTMP/rex-pair-scratch.Sym123" ]
  assert [ -d "$TTMP/real" ]
  printf 'not json' >"$pre.scratch" # a corrupt record: nothing removed, kept
  run scratch_rm "$pre"
  assert_failure
  assert [ -f "$pre.scratch" ]
  # The real thing is removed, with its record.
  mkdir -p "$TTMP/rex-pair-scratch.Ok1234/d"
  jq -n --arg d "$TTMP/rex-pair-scratch.Ok1234" --arg p "$TTMP" '{dir: $d, parent: $p}' >"$pre.scratch"
  run scratch_rm "$pre"
  assert_success
  assert [ ! -e "$TTMP/rex-pair-scratch.Ok1234" ]
  assert [ ! -e "$pre.scratch" ]
}

@test "claude and gemini get no scratch folder: cwd is the repo, nothing recorded" {
  REX_PAIR_REVIEWER=claude cr_start rev-scr-0012
  assert_success
  assert_equal "$(call_value 1 cwd)" "$TREPO"
  run ls "$(run_dir rev-scr-0012)"
  refute_output --partial '.scratch'
  export REX_PAIR_REVIEWER=gemini REX_PAIR_ALLOW_UNSANDBOXED=1 GEMINI_API_KEY=test-key
  export REX_PAIR_TEST_GEMINI_SYSDIR="$BATS_TEST_TMPDIR/gemini-sys"
  mkdir -p "$REX_PAIR_TEST_GEMINI_SYSDIR"
  other="$PLANS/other.md"
  cp "$PLAN" "$other"
  cr_start rev-scr-0013 "$other"
  assert_success
  assert_equal "$(call_value 2 cwd)" "$TREPO"
  assert_equal "$(scratch_left)" 0
}

@test "the repo comes from the environment at --start, not the current folder" {
  cd "$BATS_TEST_TMPDIR"
  cr_start rev-repo-001
  assert_equal "$(jq -r .repo "$(run_dir rev-repo-001)/run.json")" "$TREPO"
}

@test "--start needs a repo in the environment" {
  unset REX_PAIR_REPO
  cr_start rev-norepo-1
  assert_equal "$status" 2
  assert_output --partial 'REX_PAIR_REPO is not set'
}

@test "a review ID can't be reused for the same plan" {
  cr_start rev-dup-0001
  cr_start rev-dup-0001
  assert_equal "$status" 2
  assert_output --partial 'already used'
}

@test "a round for a review that isn't the plan's current one is refused" {
  cr_start rev-first-01
  cr_start rev-second-1
  cr_round rev-first-01
  assert_equal "$status" 2
  assert_output --partial 'not this plan'
}

# ---- Outcomes ------------------------------------------------------------------------------

@test "no verdict line: outcome invalid" {
  MOCK_VERDICT=none cr_start rev-noverd-1
  assert_failure
  assert_equal "$(status_of rev-noverd-1 outcome round-1)" invalid
  assert_equal "$(status_of rev-noverd-1 verdict round-1)" null
}

@test "reviewer exits non-zero: outcome failed, stderr kept in the status" {
  MOCK_EXIT=3 MOCK_STDERR='model overloaded' cr_start rev-fail-001
  assert_failure
  assert_equal "$(status_of rev-fail-001 outcome round-1)" failed
  assert_equal "$(status_of rev-fail-001 exit_code round-1)" 3
  run status_of rev-fail-001 stderr_tail round-1
  assert_output --partial 'model overloaded'
}

@test "the verdict must be the last non-empty line, exactly" {
  body="$BATS_TEST_TMPDIR/body.md"
  printf 'VERDICT: SHIP\n\nbut then more text\n' >"$body"
  MOCK_BODY_FILE="$body" cr_start rev-vlast-01
  assert_equal "$(status_of rev-vlast-01 outcome round-1)" invalid

  printf 'Findings.\nVERDICT: SHIP   \r\n\n\n' >"$body"
  MOCK_BODY_FILE="$body" cr_round rev-vlast-01
  assert_equal "$(status_of rev-vlast-01 verdict round-2)" SHIP

  printf 'Findings.\nVERDICT: SHIP or HOLD\n' >"$body"
  MOCK_BODY_FILE="$body" cr_round rev-vlast-01
  assert_equal "$(status_of rev-vlast-01 outcome round-3)" invalid

  printf 'Findings.\nverdict: ship\n' >"$body"
  MOCK_BODY_FILE="$body" cr_round rev-vlast-01
  assert_equal "$(status_of rev-vlast-01 outcome round-4)" invalid
}

@test "timeout: the whole reviewer process group is ended and the outcome is timeout" {
  pidfile="$BATS_TEST_TMPDIR/child.pid"
  REX_PAIR_TIMEOUT=2 MOCK_SLEEP=60 MOCK_CHILD_PIDFILE="$pidfile" cr_start rev-tmout-01
  assert_failure
  assert_equal "$(status_of rev-tmout-01 outcome round-1)" timeout
  assert wait_for 15 dead "$(cat "$pidfile")"
}

@test "a grandchild the reviewer leaves behind is ended when the round finishes" {
  pidfile="$BATS_TEST_TMPDIR/child.pid"
  MOCK_CHILD_PIDFILE="$pidfile" cr_start rev-orphan-1
  assert_success
  assert wait_for 15 dead "$(cat "$pidfile")"
}

# ---- Diff audits ------------------------------------------------------------------------------

@test "a diff audit writes the patch, lists untracked files, and doesn't affect the gate" {
  cr_start rev-diff-001
  printf 'changed\n' >>"$TREPO/file.txt"
  printf 'new\n' >"$TREPO/added.txt"
  MOCK_VERDICT=HOLD cr_diff rev-diff-001
  rd="$(run_dir rev-diff-001)"
  assert_equal "$(status_of rev-diff-001 verdict diff-1)" HOLD
  run cat "$rd/diff-1.patch"
  assert_output --partial '+changed'
  assert_output --partial 'added.txt'
  run grep -F 'auditing an implementation' "$rd/diff-1.prompt.txt"
  assert_success
  cr_check # the gate reads plan rounds only: still SHIP
  assert_success
}

@test "a diff audit for a review that isn't current is refused" {
  cr_start rev-dcur-001
  cr_start rev-dcur-002
  cr_diff rev-dcur-001
  assert_equal "$status" 2
}

# ---- Crashes, locks, stop -------------------------------------------------------------------------

@test "the runner killed with -9: the next round refuses while the reviewer lives; stop ends it and marks the round abandoned" {
  started="$BATS_TEST_TMPDIR/started"
  MOCK_SLEEP=120 MOCK_STARTED="$started" cr_round_bg start rev-crash-01
  assert wait_for 15 test -f "$started"
  rd="$(run_dir rev-crash-01)"
  assert wait_for 15 test "$(jq -r '.pgid // empty' "$rd/round-1.status.json" 2>/dev/null)" != ""
  pgid="$(jq -r .pgid "$rd/round-1.status.json")"
  kill -9 "$CR_BG_PID"
  assert wait_for 15 dead "$CR_BG_PID"

  # The dead runner's lock fails closed (no automatic reclaim) and says how to recover.
  cr_round rev-crash-01
  assert_equal "$status" 2
  assert_output --partial 'stale lock'
  assert_output --partial ' stop -- '

  cr_stop
  assert_success
  assert wait_for 15 dead "-$pgid"
  assert_equal "$(status_of rev-crash-01 outcome round-1)" abandoned

  MOCK_VERDICT=SHIP cr_round rev-crash-01
  assert_success
  assert_equal "$(status_of rev-crash-01 verdict round-2)" SHIP
}

@test "editing the plan during a round: the round reviews the frozen copy, the gate sees the change" {
  started="$BATS_TEST_TMPDIR/started"
  release="$BATS_TEST_TMPDIR/release"
  MOCK_STARTED="$started" MOCK_RELEASE="$release" cr_round_bg start rev-edit-001
  assert wait_for 15 test -f "$started"
  # The reviewer is blocked on the release file, so the round is certainly still running.
  assert_equal "$(status_of rev-edit-001 outcome round-1)" running
  printf 'edited mid-round\n' >>"$PLAN"
  : >"$release"
  wait "$CR_BG_PID"
  assert_equal "$(status_of rev-edit-001 outcome round-1)" ok
  run grep -F 'edited mid-round' "$(run_dir rev-edit-001)/round-1.plan.md"
  assert_failure
  cr_check
  assert_equal "$status" 2
  assert_output --partial 'plan changed'
}

# ---- Restructure: fixes and new behavior (each fails on v5) ---------------------------------

@test "stop also ends a stuck diff audit, so the next audit can run (v5 defect 1)" {
  cr_start rev-stopdiff
  started="$BATS_TEST_TMPDIR/started"
  rd="$(run_dir rev-stopdiff)"
  MOCK_SLEEP=120 MOCK_STARTED="$started" "$CR" review --diff --run rev-stopdiff -- "$PLAN" >/dev/null 2>&1 3>&- &
  CR_BG_PID=$!
  assert wait_for 15 test -f "$started"
  assert wait_for 15 test "$(jq -r '.pgid // empty' "$rd/diff-1.status.json" 2>/dev/null)" != ""
  pgid="$(jq -r .pgid "$rd/diff-1.status.json")"
  kill -9 "$CR_BG_PID"
  assert wait_for 15 dead "$CR_BG_PID"

  cr_stop
  assert_success
  assert wait_for 15 dead "-$pgid"
  assert_equal "$(status_of rev-stopdiff outcome diff-1)" abandoned
  MOCK_VERDICT=SHIP cr_diff rev-stopdiff
  assert_success
}

@test "a failed round leaves no review.md.tmp behind (v5 defect 3)" {
  MOCK_EXIT=1 cr_start rev-tmpgone
  assert_failure
  run ls "$(run_dir rev-tmpgone)"
  refute_output --partial '.tmp'
}

@test "help text is generated, not read from the script's own lines (v5 defect 4)" {
  run "$CR" --help
  assert_success
  assert_output --partial 'review --start --run RUN -- PLAN'
  assert_output --partial 'REX_PAIR_REVIEWER'
  run "$CR"
  assert_equal "$status" 2
  assert_output --partial 'Usage:'
}

@test "a diff audit covers committed and uncommitted changes since the review's base (R1-5)" {
  cr_start rev-base-001
  base="$(git -C "$TREPO" rev-parse HEAD)"
  assert_equal "$(jq -r .base "$(run_dir rev-base-001)/run.json")" "$base"
  printf 'committed change\n' >>"$TREPO/file.txt"
  git -C "$TREPO" commit -qam step
  printf 'uncommitted change\n' >"$TREPO/other.txt"
  git -C "$TREPO" add other.txt
  printf 'brand new\n' >"$TREPO/untracked.txt"

  cr_diff rev-base-001
  assert_success
  rd="$(run_dir rev-base-001)"
  run cat "$rd/diff-1.patch"
  assert_output --partial '+committed change'
  assert_output --partial '+uncommitted change'
  assert_output --partial 'untracked.txt'
  assert_equal "$(status_of rev-base-001 base_commit diff-1)" "$base"
  run grep -F "$base" "$rd/diff-1.prompt.txt"
  assert_success
}

@test "--base audits from another commit; a bad ref is refused" {
  cr_start rev-base-002
  printf 'one\n' >>"$TREPO/file.txt"
  git -C "$TREPO" commit -qam one
  mid="$(git -C "$TREPO" rev-parse HEAD)"
  printf 'two\n' >>"$TREPO/file.txt"
  git -C "$TREPO" commit -qam two

  cr_diff rev-base-002 "$PLAN" --base "$mid"
  assert_success
  run cat "$(run_dir rev-base-002)/diff-1.patch"
  assert_output --partial '+two'
  refute_output --partial '+one'

  cr_diff rev-base-002 "$PLAN" --base no-such-ref
  assert_equal "$status" 2
  assert_output --partial 'is not a commit'
}

@test "--base is only for --diff" {
  cr_start rev-base-003
  run "$CR" review --run rev-base-003 --base HEAD -- "$PLAN"
  assert_equal "$status" 2
  assert_output --partial 'only applies to --diff'
}

@test "the reviewer never sees the variables that switch the gate on" {
  REX_PAIR=1 CODEX_REVIEW=1 cr_start rev-envgone
  assert_success
  run grep '^env_' "$MOCK_LOG"
  assert_line 'env_CODEX_REVIEW=<unset>'
  assert_line 'env_REX_PAIR=<unset>'
}

@test "run.json and each status record the reviewer" {
  cr_start rev-reviewer
  assert_equal "$(jq -r .reviewer "$(run_dir rev-reviewer)/run.json")" codex
  assert_equal "$(status_of rev-reviewer reviewer round-1)" codex
}

@test "an unknown reviewer is refused before anything is written" {
  REX_PAIR_REVIEWER=nope cr_start rev-badrev1
  assert_equal "$status" 2
  assert_output --partial 'unknown reviewer: nope'
  REX_PAIR_REVIEWER='../../etc' cr_start rev-badrev2
  assert_equal "$status" 2
  assert [ ! -d "$(run_dir rev-badrev1)" ]
}

@test "dir prints the plan's review folder" {
  run "$CR" dir -- "$PLAN"
  assert_success
  assert_output "$(plan_dir)"
}

@test "messages give runnable commands with the full path and a quoted plan path" {
  odd="$PLANS/it's.md"
  cp "$PLAN" "$odd"
  cr_check "$odd"
  assert_equal "$status" 2
  assert_output --partial "'$CR' review --start"
  assert_output --partial "-- '$PLANS/it'\\''s.md'"
}

@test "a second diff audit's prompt lists the earlier audit, and both prompts end with the reviewer's tools" {
  cr_start rev-diff2-001
  printf 'x\n' >>"$TREPO/file.txt"
  MOCK_VERDICT=HOLD cr_diff rev-diff2-001
  MOCK_VERDICT=SHIP cr_diff rev-diff2-001
  rd="$(run_dir rev-diff2-001)"
  run grep -A1 'Your earlier audits:' "$rd/diff-2.prompt.txt"
  assert_output --partial "$rd/diff-1.review.md"
  run grep -c 'Your earlier audits:' "$rd/diff-1.prompt.txt"
  assert_output 0
  for f in round-1 diff-1 diff-2; do
    run tail -n 1 "$rd/$f.prompt.txt"
    assert_output --partial 'Your tools:'
  done
}
