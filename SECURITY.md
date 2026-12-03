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
- **Reviewers and their read-only mode.**
  - *codex*: OS sandbox (`codex exec -s read-only`). It can read the machine and run
    read-only commands such as tests; it can't write.
  - *claude*: enforced by Claude Code, not the OS. It runs with `--tools Read,Grep,Glob`
    (no write or code-running tool exists in the session), `--permission-mode dontAsk`,
    `--restricted` (no Bash, and your user/project settings and hooks don't load) and
    `--strict-mcp-config` (no MCP servers). `--add-dir` grants read access to the review
    folder only. Checked live on Claude Code 2.1.335: told to create and edit files, the
    reviewer had no tool to do it and the repo was unchanged. It can't run tests.
  - *gemini* (experimental): enforced by Gemini CLI, not the OS. Refused unless
    `REX_PAIR_ALLOW_UNSANDBOXED=1`, because it was checked against the Gemini CLI 0.72
    source, not yet in a live run. Four layers:
    - `--admin-policy share/rex-pair/gemini-policy.toml`: Admin-tier rules that deny every
      tool except `read_file`, `read_many_files`, `list_directory`, `glob` and `grep_search`.
      They beat user policies, `--allowed-tools` and YOLO, and denied tools are hidden from
      the model.
    - `GEMINI_CLI_HOME` set to a clean home inside the review folder, so your Gemini hooks,
      extensions, policies, MCP servers and login don't load. Auth comes from
      `GEMINI_API_KEY` or Vertex env vars.
    - `GEMINI_RESTRICTED_MODE=true` (never `--skip-trust`), so the repo is untrusted and its
      `.gemini/settings.json`, hooks, MCP servers and `.env` don't load.
    - `--approval-mode default`, `-e none`, and an MCP allowlist that matches nothing.

    `doctor` and `review` refuse it if a system admin policy dir
    (`/Library/Application Support/GeminiCli/policies`, `/etc/gemini-cli/policies`) holds
    any `.toml`, because Gemini then ignores `--admin-policy`.

    Residual risks:
    - A root-owned system `settings.json` (an administrator's) still applies.
    - Gemini expands `@path` tokens in the prompt itself (read-only).
    - Gemini writes its own chat logs to the review folder's `gemini-home`.
    - The project's `.gemini/agents` still load, but invoking them is a denied tool call.

    It can't run tests.
- **Pids are not trusted alone.** Locks and status files record `PID@START`. A process
  counts as alive, or gets signalled, only if its start time still matches, so a pid
  reused after a crash or reboot is never mistaken for a reviewer or killed.
- **`stop` won't end a live review** unless given `--force`.
- **Accepted risk:** `rex-pair skip` lets a plan through without SHIP, for the plan's exact
  text. It's an escape hatch for the user, and Claude itself could run it, so it isn't a
  security boundary. The gate makes that less likely, not impossible:
  - The block reasons Claude sees never mention `skip`.
  - The command is shown to the user as a hook `systemMessage` on stdout, with exit 2.
    Claude Code 2.1.336 shows that to the user and not the model. This isn't documented,
    so a later version may not show it at all, but the block holds either way.
  - Claude can still learn of `skip` from `rex-pair --help`, or from the output of a
    `! rex-pair skip`. The hint says to run it in a terminal for that reason.
