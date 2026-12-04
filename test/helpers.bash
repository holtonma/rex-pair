# Shared setup for every bats file: `load '../helpers'` (or '../../helpers').
# Every test gets its own HOME and scratch dirs under BATS_TEST_TMPDIR, so nothing
# a test does can touch the developer's real ~/.claude, ~/.zshrc or plans.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
export REPO_ROOT

load "$REPO_ROOT/.deps/bats-support/load"
load "$REPO_ROOT/.deps/bats-assert/load"

# Skip a test that needs real process information (ps, and sysctl on macOS) where that is
# blocked, as in Codex's sandbox. Never in CI: there these tests must run, and fail loudly.
needs_proc_info() {
  [ -n "${CI:-}" ] && return 0
  if ! ps -o pid= -p "$$" >/dev/null 2>&1 ||
    { [ "$(uname -s)" = Darwin ] && ! sysctl -n kern.boottime >/dev/null 2>&1; }; then
    skip "ps/sysctl blocked here (for example Codex's sandbox)"
  fi
}

# A private, empty HOME for this test.
use_temp_home() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
}
