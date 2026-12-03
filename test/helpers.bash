# Shared setup for every bats file: `load '../helpers'` (or '../../helpers').
# Every test gets its own HOME and scratch dirs under BATS_TEST_TMPDIR, so nothing
# a test does can touch the developer's real ~/.claude, ~/.zshrc or plans.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
export REPO_ROOT

load "$REPO_ROOT/.deps/bats-support/load"
load "$REPO_ROOT/.deps/bats-assert/load"

# A private, empty HOME for this test.
use_temp_home() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
}
