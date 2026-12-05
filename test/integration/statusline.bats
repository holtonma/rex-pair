#!/usr/bin/env bats
# `rex-pair statusline`: one line for Claude Code's status line, about this session's review.

load '../helpers'
load '../lib/cr'

SID=0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d

setup() {
  cr_setup
  export NO_COLOR=1
  unset REX_PAIR_COLOR
}

# statusline with Claude Code's JSON: SESSION-ID PROJECT-DIR [CURRENT-DIR]
sl() {
  local json
  json="$(jq -cn --arg s "$1" --arg p "$2" --arg c "${3:-$2}" \
    '{session_id: $s, cwd: $c, workspace: {current_dir: $c, project_dir: $p}}')"
  run --separate-stderr "$CR" statusline <<<"$json"
}
# Every path under the plans folder with its mtime, sorted.
# shellcheck disable=SC2153 # PLANS is set by cr_setup
tree_state() { perl -MFile::Find -e 'find(sub { print "$File::Find::name ", (lstat)[9], "\n" }, $ARGV[0])' "$PLANS" | sort; }
now_ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
ago() { perl -e '$t = time - $ARGV[0]; utime($t, $t, $ARGV[1]) or die' "$1" "$2"; } # SECONDS PATH

bats_require_minimum_version 1.5.0

@test "statusline: nothing to show, empty or broken input: no output, no error, exit 0" {
  sl "$SID" "$TREPO"
  assert_success
  assert_output ''
  assert_equal "$stderr" ''
  MOCK_VERDICT=SHIP cr_start rev-sl-0001
  for input in '' 'not json' '[1,2]' '{"session_id": 5, "workspace": "x"}'; do
    run --separate-stderr "$CR" statusline <<<"$input"
    assert_success
    assert_output ''
    assert_equal "$stderr" ''
  done
}

@test "statusline: the session's own plan wins over a newer review of the same repo" {
  mine="$PLANS/some-words-of-$SID.md"
  printf '# Mine\n' >"$mine"
  MOCK_VERDICT=SHIP cr_start rev-sl-0002 "$mine"
  MOCK_VERDICT=HOLD cr_start rev-sl-0003 # the other plan, newer
  sl "$SID" "$TREPO"
  assert_success
  assert_output 'rex-pair ✅ SHIP · round 1 · gate open'
}

@test "statusline: otherwise the newest review of this repo, with its plan name; not another repo's" {
  MOCK_VERDICT=SHIP cr_start rev-sl-0004
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ✅ SHIP · round 1 · gate open · my-plan.md'
  # Through a symlink to the repo, and as the current folder only.
  ln -s "$TREPO" "$BATS_TEST_TMPDIR/link"
  sl "$SID" "/nowhere" "$BATS_TEST_TMPDIR/link"
  assert_output 'rex-pair ✅ SHIP · round 1 · gate open · my-plan.md'
  other="$BATS_TEST_TMPDIR/other"
  mkdir -p "$other"
  sl "$SID" "$other"
  assert_output ''
}

@test "statusline: a repo review idle for more than 12 hours isn't shown; a fresh unreadable or new one beats an older SHIP" {
  MOCK_VERDICT=SHIP cr_start rev-sl-0005
  ago 50000 "$(run_dir rev-sl-0005)"
  sl "$SID" "$TREPO"
  assert_output ''
  ago 3600 "$(run_dir rev-sl-0005)" # an older SHIP, but within 12 hours

  # A fresh review of another plan in the same repo, whose status can't be read.
  PLAN="$PLANS/second.md"
  printf '# Second\n' >"$PLAN"
  MOCK_VERDICT=SHIP cr_start rev-sl-0006
  printf 'not json' >"$(run_dir rev-sl-0006)/round-1.status.json"
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ⚠ round 1 unreadable · second.md'

  # A fresh review with no rounds yet.
  PLAN="$PLANS/third.md"
  printf '# Third\n' >"$PLAN"
  fake_round rev-sl-0007 1 ok SHIP
  rm "$(run_dir rev-sl-0007)/round-1.status.json"
  sl "$SID" "$TREPO"
  assert_output 'rex-pair · review started · third.md'
}

@test "statusline: a broken environment prints nothing and exits 0" {
  MOCK_VERDICT=SHIP cr_start rev-sl-0008
  REX_PAIR_TIMEOUT=broken sl "$SID" "$TREPO"
  assert_success
  assert_output --partial 'SHIP'
  assert_equal "$stderr" ''
  REX_PAIR_PLANS="$BATS_TEST_TMPDIR/missing" sl "$SID" "$TREPO"
  assert_success
  assert_output ''
  assert_equal "$stderr" ''
  # No jq on PATH: only the basics the script itself needs.
  bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin"
  for c in bash cat dirname basename head date ls; do ln -s "$(command -v "$c")" "$bin/$c"; done
  json="{\"session_id\": \"$SID\"}"
  run --separate-stderr env PATH="$bin" "$CR" statusline <<<"$json"
  assert_success
  assert_output ''
  assert_equal "$stderr" ''
}

@test "statusline: a long history doesn't slow it down" {
  root="$PLANS/$CR_REVIEWS"
  for i in $(seq 1 300); do
    rd="$root/p$i/runs/old-run-$i"
    mkdir -p "$rd"
    printf 'old-run-%s\n' "$i" >"$root/p$i/current"
    printf '{"plan":"%s/x%s.md","repo":"/elsewhere"}\n' "$PLANS" "$i" >"$rd/run.json"
    for n in 1 2 3 4 5 6 7 8 9 10; do
      printf '{"outcome":"ok","verdict":"HOLD"}\n' >"$rd/round-$n.status.json"
    done
    ago 90000 "$rd"
  done
  MOCK_VERDICT=SHIP cr_start rev-sl-0009
  start=$SECONDS
  sl "$SID" "$TREPO"
  [ $((SECONDS - start)) -lt 5 ] || fail "statusline took $((SECONDS - start)) s"
  assert_output 'rex-pair ✅ SHIP · round 1 · gate open · my-plan.md'
}

@test "statusline: HOLD with findings, failed, timeout, invalid, an audit, a plan edited after SHIP" {
  PLAN="$PLANS/words-of-$SID.md"
  printf '# Plan\n' >"$PLAN"
  body="$BATS_TEST_TMPDIR/body.md"
  printf '%s\n' '1. **High — a**' '2. **Medium — b**' '3. **Low — c**' '' 'VERDICT: HOLD' >"$body"
  MOCK_BODY_FILE="$body" cr_start rev-sl-0010
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ✋ HOLD · round 1 · 3 findings'
  MOCK_EXIT=1 cr_round rev-sl-0010
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ❌ round 2 FAILED (said SHIP)'
  REX_PAIR_TIMEOUT=2 MOCK_SLEEP=60 cr_round rev-sl-0010
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ❌ round 3 TIMEOUT'
  MOCK_VERDICT=none cr_round rev-sl-0010
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ❌ round 4 INVALID'
  MOCK_VERDICT=SHIP cr_round rev-sl-0010
  MOCK_VERDICT=SHIP cr_diff rev-sl-0010
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ✅ SHIP · audit 1 · gate open'
  printf 'edited\n' >>"$PLAN"
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ✅ SHIP · audit 1 · gate blocked'
}

@test "statusline: a running round shows its time; a dead runner says to stop" {
  PLAN="$PLANS/words-of-$SID.md"
  printf '# Plan\n' >"$PLAN"
  started="$BATS_TEST_TMPDIR/started" RELEASE="$BATS_TEST_TMPDIR/release"
  MOCK_VERDICT=SHIP MOCK_STARTED="$started" MOCK_RELEASE="$RELEASE" cr_round_bg start rev-sl-0011
  assert wait_for 15 test -f "$started"
  sl "$SID" "$TREPO"
  assert_output --regexp '^rex-pair ⏳ round 1 · codex · [0-9]+s$'
  : >"$RELEASE"
  wait "$CR_BG_PID"
  CR_BG_PID=""
  sleep 0 &
  gone=$!
  wait "$gone"
  s="$(run_dir rev-sl-0011)/round-1.status.json"
  jq --arg id "$gone@x" '.outcome = "running" | .finished_at = null | .runner_id = $id' "$s" >"$s.new"
  mv "$s.new" "$s"
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ⚠ round 1 stalled · rex-pair stop'
}

@test "statusline: colors by default, none with NO_COLOR or REX_PAIR_COLOR=never" {
  MOCK_VERDICT=SHIP cr_start rev-sl-0012
  unset NO_COLOR
  sl "$SID" "$TREPO"
  assert_output $'\033[32mrex-pair ✅ SHIP · round 1 · gate open · my-plan.md\033[0m'
  REX_PAIR_COLOR=never sl "$SID" "$TREPO"
  assert_output 'rex-pair ✅ SHIP · round 1 · gate open · my-plan.md'
  NO_COLOR=1 sl "$SID" "$TREPO"
  assert_output 'rex-pair ✅ SHIP · round 1 · gate open · my-plan.md'
}

@test "statusline: hostile names stay clean, and a session id is never a pattern" {
  PLAN="$PLANS/$(printf 'evil\033[2J')-of-$SID.md"
  printf '# Plan\n' >"$PLAN"
  MOCK_VERDICT=SHIP cr_start rev-sl-0013
  sl "/nowhere" "$TREPO" # no session match: shown by repo, with the plan name
  [[ "$output" != *$'\033'* ]] || fail "ESC reached the status line"
  assert_output 'rex-pair ✅ SHIP · round 1 · gate open · evil[2J-of-0a1b2c3d-4e5f'
  # A pattern as the session id matches nothing, even with no repo to fall back on.
  for bad in '*' '*-*-*-*-*' '../*' "$SID/.."; do
    sl "$bad" /nowhere
    assert_output ''
  done
}

@test "statusline: read-only, and one broken review folder doesn't hide another" {
  MOCK_VERDICT=SHIP cr_start rev-sl-0014
  # A newer review folder with a broken run.json and current.
  bad="$PLANS/$CR_REVIEWS/broken/runs/broken-run-1"
  mkdir -p "$bad"
  printf 'broken-run-1\n' >"$PLANS/$CR_REVIEWS/broken/current"
  printf '{not json' >"$bad/run.json"
  bad2="$PLANS/$CR_REVIEWS/broken2/runs/broken-run-2"
  mkdir -p "$bad2"
  printf '\n' >"$PLANS/$CR_REVIEWS/broken2/current"
  before="$(tree_state)"
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ✅ SHIP · round 1 · gate open · my-plan.md'
  assert_equal "$stderr" ''
  after="$(tree_state)"
  assert_equal "$after" "$before"
}

@test "statusline: a broken session match falls back to the repo's review" {
  MOCK_VERDICT=SHIP cr_start rev-sl-0016 # my-plan.md, a valid repo review
  mine="$PLANS/words-of-$SID.md"
  printf '# Mine\n' >"$mine"
  pd="$(plan_dir "$mine")"
  mkdir -p "$pd/runs/bad-run-0001"
  printf 'bad-run-0001\n' >"$pd/current"
  printf '{not json' >"$pd/runs/bad-run-0001/run.json"
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ✅ SHIP · round 1 · gate open · my-plan.md'
  printf 'NOT A RUN ID\n' >"$pd/current"
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ✅ SHIP · round 1 · gate open · my-plan.md'
}

@test "statusline: an expired review doesn't hide an older one that is still running" {
  # The older review: marked running by a runner that is gone, idle for 60000 s.
  PLAN="$PLANS/older.md"
  printf '# Older\n' >"$PLAN"
  MOCK_VERDICT=SHIP cr_start rev-sl-0017
  sleep 0 &
  gone=$!
  wait "$gone"
  s="$(run_dir rev-sl-0017)/round-1.status.json"
  jq --arg id "$gone@x" '.outcome = "running" | .finished_at = null | .runner_id = $id' "$s" >"$s.new"
  mv "$s.new" "$s"
  ago 60000 "$(run_dir rev-sl-0017)"
  # A newer review, finished and expired (50000 s).
  PLAN="$PLANS/newer.md"
  printf '# Newer\n' >"$PLAN"
  MOCK_VERDICT=SHIP cr_start rev-sl-0018
  ago 50000 "$(run_dir rev-sl-0018)"
  sl "$SID" "$TREPO"
  assert_output 'rex-pair ⚠ round 1 stalled · rex-pair stop · older.md'
}

@test "statusline: many expired reviews of this repo cost no gate checks" {
  for i in $(seq 1 25); do
    PLAN="$PLANS/expired-$i.md"
    printf '# Plan %s\n' "$i" >"$PLAN"
    fake_round "exp-run-$(printf '%04d' "$i")" 1 ok SHIP
    ago 90000 "$(run_dir "exp-run-$(printf '%04d' "$i")")"
  done
  # Building a full record (a gate check) for each took about 1.8 s here; cheap reads, 0.3 s.
  start="$(now_ms)"
  sl "$SID" "$TREPO"
  took=$(($(now_ms) - start))
  assert_output ''
  [ "$took" -lt 1200 ] || fail "statusline took $took ms for 20 expired reviews"
}

@test "program status: working, then done or error, only when asked or in a Rex terminal" {
  ps1=$'\033]7501;id=rex-pair:app=codex:state=working\033\\'
  REX_PAIR_PROGRAM_STATUS=always MOCK_VERDICT=SHIP cr_start rev-sl-0015
  assert_output --partial $'\033]7501;state=idle:app=codex\033\\'"$ps1"
  assert_output --partial $'\033]7501;id=rex-pair:app=codex:state=done\033\\'
  REX_PAIR_PROGRAM_STATUS=always MOCK_EXIT=1 cr_round rev-sl-0015
  assert_output --partial $'\033]7501;id=rex-pair:app=codex:state=error\033\\'
  refute_output --partial 'state=done'
  # An early exit after the round exists.
  mkdir "$(run_dir rev-sl-0015)/round-3.scratch"
  REX_PAIR_PROGRAM_STATUS=always cr_round rev-sl-0015
  assert_failure
  assert_output --partial $'\033]7501;id=rex-pair:app=codex:state=error\033\\'
  # Default: not a terminal, so none; never: none.
  REX_BLOCK=block:x MOCK_VERDICT=SHIP cr_round rev-sl-0015
  refute_output --partial ']7501;'
  REX_PAIR_PROGRAM_STATUS=never MOCK_VERDICT=SHIP cr_round rev-sl-0015
  refute_output --partial ']7501;'
}

@test "program status: a fallback's new run moves the pane's chip to the new reviewer" {
  root=$'\033]7501;state=idle:app='
  REX_PAIR_PROGRAM_STATUS=always MOCK_VERDICT=HOLD cr_start rev-sl-fb-a
  assert_success
  assert_output --partial "${root}codex"$'\033\\\033]7501;id=rex-pair:app=codex:state=working'
  # Greenlight's fallback: a new run with another reviewer, in the same pane.
  REX_PAIR_PROGRAM_STATUS=always REX_PAIR_REVIEWER=claude MOCK_VERDICT=SHIP cr_start rev-sl-fb-b
  assert_success
  assert_output --partial "${root}claude-code"$'\033\\\033]7501;id=rex-pair:app=claude-code:state=working'
  assert_output --partial $'\033]7501;id=rex-pair:app=claude-code:state=done\033\\'
  refute_output --partial 'app=codex'
  REX_PAIR_PROGRAM_STATUS=never REX_PAIR_REVIEWER=claude MOCK_VERDICT=SHIP cr_start rev-sl-fb-c
  assert_success
  refute_output --partial ']7501;'
}
