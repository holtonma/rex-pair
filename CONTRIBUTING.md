# Contributing to rex-pair

Thanks for helping. rex-pair guards a review gate, so correctness and safety come before
features.

## Setup

```sh
git clone https://github.com/holtonma/rex-pair && cd rex-pair
make deps    # pinned bats-core, bats-support, bats-assert into .deps/
make hooks   # pre-commit: lint + unit tests on every commit
make check   # everything CI runs
```

You need `bash`, `jq`, `git`, `shellcheck` and `shfmt` (`brew install jq shellcheck shfmt`).
`gitleaks` is optional locally; CI always runs it.

## Rules

The code rules live in [CLAUDE.md](CLAUDE.md) and apply to people and agents alike. The
short version: the code must run on bash 3.2, quote everything, use no `eval`, and treat plan
and review text as data. The gate fails closed. Every behavior change needs a test.

## Pull requests

- One focused change per PR, with tests. Fill in the PR template.
- If you change a reviewer adapter, run `make smoke REVIEWER=<name>` and paste the result.
- New reviewer adapters must explain how the CLI is held read-only and include contract
  tests (see `test/adapters/`).

## Reporting security issues

Please don't open a public issue. See [SECURITY.md](SECURITY.md).
