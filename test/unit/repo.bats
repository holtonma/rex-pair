#!/usr/bin/env bats
# Repository hygiene: what every commit must keep true.

load '../helpers'

# Shell scripts under version control (by shebang), excluding the unmodified legacy import.
shell_scripts() {
  git -C "$REPO_ROOT" ls-files -co --exclude-standard | while IFS= read -r f; do
    case "$f" in legacy/* | *.bats) continue ;; esac
    [[ -f "$REPO_ROOT/$f" ]] || continue
    case "$(head -n 1 "$REPO_ROOT/$f")" in '#!'*sh) printf '%s\n' "$f" ;; esac
  done
}

@test "every shell script parses with the macOS system bash (3.2)" {
  [[ -x /bin/bash ]] || skip "no /bin/bash"
  while IFS= read -r f; do
    run /bin/bash -n "$REPO_ROOT/$f"
    assert_success
  done < <(shell_scripts)
}

@test "every shell script is executable" {
  while IFS= read -r f; do
    [[ -x "$REPO_ROOT/$f" ]] || fail "not executable: $f"
  done < <(shell_scripts)
}

@test "the lint home-path check catches a personal path and allows placeholders" {
  # Same expression as scripts/lint.
  home_re='/(Users|home)/[A-Za-z0-9._-]+'
  # Assembled so this file doesn't trip the very check it tests.
  run grep -E "$home_re" <<<"see /Us""ers/alice/git"
  assert_success
  run grep -E "$home_re" <<<"see /Users/<name>/git or ~/git"
  assert_failure
}

@test "make help lists the core targets" {
  run make -C "$REPO_ROOT" --no-print-directory help
  assert_success
  for t in deps hooks lint test check smoke; do
    assert_output --partial "$t"
  done
}
