# Security

## Reporting a vulnerability

Please report security issues privately through
[GitHub private vulnerability reporting](https://github.com/holtonma/rex-pair/security/advisories/new),
not in a public issue. You'll get an acknowledgement within a few days.

## Threat model

<!-- Filled in as the implementation lands (plan step 6). Summary of the design: -->

- **The reviewer is untrusted and must be read-only.** Each reviewer adapter passes its CLI's
  read-only mode. How strong that is depends on the CLI (an OS sandbox for Codex, a tool
  permission policy for Claude and Gemini). `rex-pair doctor` and the README say which.
- **Plan and review text are data.** They are never evaluated or pasted into a command line.
- **The repo the reviewer reads is pinned** from the pane's environment when a review starts,
  never taken from command-line arguments.
- **SHIP is bound to the plan's SHA-256.** Editing the plan after SHIP re-locks the gate.
- **The gate fails closed.** Missing, unreadable, running, failed or timed-out reviews block
  ExitPlanMode.
- **Accepted risk:** `rex-pair skip` lets a plan through without SHIP. It's an escape hatch for
  the user, and Claude itself could run it, so it isn't a security boundary.
