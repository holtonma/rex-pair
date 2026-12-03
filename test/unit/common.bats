#!/usr/bin/env bats
# Helpers in lib/rex-pair/common.sh that every command relies on.

load '../helpers'

setup() {
  # shellcheck source=../../lib/rex-pair/common.sh
  . "$REPO_ROOT/lib/rex-pair/common.sh"
}

@test "sh_quote makes one shell word that round-trips any string" {
  # shellcheck disable=SC2016 # the literal $HOME and `x` are the point
  for s in plain 'with space' "it's" "'" "''" 'a"b' '$HOME' '`x`' 'back\slash' 'a&b|c;d' '' $'new\nline'; do
    q="$(sh_quote "$s")"
    run sh -c "printf '%s' $q"
    assert_success
    assert_output "$s"
  done
}

@test "replace_all replaces every literal occurrence, & and \\ included" {
  run replace_all 'x @P@ y @P@' '@P@' '/a&b\c'
  assert_output 'x /a&b\c y /a&b\c'
  run replace_all 'no match here' '@P@' 'z'
  assert_output 'no match here'
  run replace_all '@P@@P@' '@P@' "'q'"
  assert_output "'q''q'"
  run replace_all 'a*b?c' '*' '[x]'
  assert_output 'a[x]b?c'
}

@test "publish replaces a file atomically and leaves no temp file" {
  f="$BATS_TEST_TMPDIR/out.json"
  printf 'old\n' >"$f"
  printf 'new\n' | publish "$f"
  run cat "$f"
  assert_output 'new'
  run ls "$BATS_TEST_TMPDIR"
  refute_output --partial '.tmp.'
}

@test "test_pause is a no-op unless asked for by name" {
  REX_PAIR_TEST_PAUSE=other REX_PAIR_TEST_PAUSE_DIR="$BATS_TEST_TMPDIR" run test_pause here
  assert_success
  assert [ ! -e "$BATS_TEST_TMPDIR/here.reached" ]
}
