## What and why

<!-- What does this change do, and what problem does it solve? -->

## How it was tested

<!-- New/changed bats tests, `make check` output, a `make smoke` run if a reviewer adapter changed. -->

## Checklist

- [ ] `make check` passes (lint + all tests)
- [ ] Every behavior change has a bats test
- [ ] Bash 3.2 compatible (no associative arrays, `mapfile`, `${x,,}`, namerefs)
- [ ] The ExitPlanMode gate still fails closed
- [ ] README / SECURITY.md / CHANGELOG updated if behavior or guarantees changed
