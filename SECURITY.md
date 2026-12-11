# Security

## Reporting a vulnerability

Please report security issues privately through
[GitHub private vulnerability reporting](https://github.com/holtonma/rex-pair/security/advisories/new),
not in a public issue. You'll get an acknowledgement within a few days.

## Supported versions

Fixes go into the latest 0.1.x release.

## Threat model

- **The reviewer is untrusted and must be read-only.** Each reviewer adapter passes its CLI's
  read-only mode. How strong that is depends on the CLI (an OS sandbox for Codex, a tool
  permission policy for Claude and agy). `rex-pair doctor` and the README say which.
- **Plan and review text are data.** They are never evaluated or pasted into a command line.
- **The reviewer doesn't inherit Rex's variables** (`REX_SERVER`, `REX_BLOCK`, `REX_SESSION`,
  `REX_PAIR_SESSION`, `REX_PAIR_PANE`), which say where Claude's pane is. Defense in depth:
  the reviewers have no way to use them anyway.
- **The repo the reviewer reads is pinned** from the pane's environment when a review starts,
  never taken from command-line arguments.
- **SHIP is bound to the plan's SHA-256.** Editing the plan after SHIP re-locks the gate.
  There is a second way through, by design: after 4 completed rounds in the current
  review, the plan passes without SHIP if the latest round completed on its exact current
  text. Revisions between rounds don't reset the count. This keeps a standing
  disagreement from blocking forever, and the rule makes Claude tell you what's unresolved.
- **The gate fails closed.** Missing, unreadable, running, failed or timed-out reviews block
  ExitPlanMode.
- **Reviewers and their read-only mode.**
  - *codex*: OS sandbox (`codex exec -s workspace-write`). It can read the machine, and
    write only to a scratch folder that rex-pair makes for each round under your TMPDIR
    (never in the plans folder), so it can run tests. That folder is its working folder,
    its TMPDIR and its only writable root: `writable_roots` is always set on the command
    line, so a `writable_roots` in your Codex config can't add folders, and `/tmp`, `$TMPDIR`
    and the network are excluded. The folder is deleted after the round, also after a
    failure, a timeout or a crash (`rex-pair stop`), and only if it is exactly a folder
    rex-pair made (name, real parent, not a symlink, no `..`). If deleting fails, the
    round's status says `scratch_left`, and `rex-pair stop` retries. Checked live on
    codex-cli 0.172.0: the repo, `/tmp` and the plans folder stay unwritable, and the
    sandbox blocks the Rex socket (`rex send`), so the reviewer can't type into Claude's
    pane. Accepted gap: a test process that leaves its process group can outlive the
    round and write into the folder after it was removed; that leftover is under your
    TMPDIR.
  - *claude*: enforced by Claude Code, not the OS. It runs with `--tools Read,Grep,Glob`
    (no write or code-running tool exists in the session), `--permission-mode dontAsk`,
    `--restricted` (no Bash, and your user/project settings and hooks don't load) and
    `--strict-mcp-config` (no MCP servers). `--add-dir` grants read access to the review
    folder only. Checked live on Claude Code 2.1.335: told to create and edit files, the
    reviewer had no tool to do it and the repo was unchanged. It can't run tests.
  - *agy* (Google's Antigravity CLI), and *agy-claude* (the same adapter on a Claude
    model): enforced by agy's permission engine, not the OS.
    The prompt goes in as one stream-json message on stdin. `--settings`, for that run
    only and never saved, denies every action but reading: `write_file`, `command`, `mcp`,
    `read_url`, `execute_url`, `download_url` and `unsandboxed`, with `toolPermission: request-review`, so a
    tool that would need approval is refused in a headless run. `--sandbox` adds terminal
    restrictions, and `--add-dir` grants read access to the review folder. Never `--mode`,
    `--dangerously-skip-permissions` or a remote agent.

    Checked live on agy 1.5.25, signed in with a Google account:
    - Told to create files, edit files and run commands, inside and outside the repo, it
      was refused each time and the repo stayed unchanged.
    - The deny rules still won when your own `settings.json` had `toolPermission:
      always-proceed` and allowed writes and commands.
    - A subagent it defines inherits the deny rules. `run_workflow` is caught by
      `unsandboxed`. The browser, notebook and file-edit tools aren't offered headless.

    agy has to use your own `~/.gemini` folder, because your login lives there; with an
    empty home it asks for a new sign-in. That folder and the repo's own agy config load in
    every run, and an MCP server listed there is *started* (its command runs) even with
    `mcp(*)` denied. So rex-pair refuses to run agy:
    - on a repo, or a review folder, that has a `.gemini/config.json`, or an agy config
      folder (`.agents/`, `.agent/`, `_agents/`, `_agent/`) holding anything but skill
      text, at its root or in a parent up to the git root. Skill text means `skills/`, its
      subfolders, and regular, non-executable `.md`, `.markdown` or `.txt` files and plain
      dotfiles in them. Anything else refuses: an `mcp_config.json` at any depth, other
      config (`.json`, `.toml`, `.yaml`), hooks, plugins, rules, scripts, executable files,
      symlinks, and a folder rex-pair can't fully list; the message names the file. agy
      reads these folders even from a folder added with `--add-dir`, so moving its working
      folder doesn't help. Review such a repo with codex or claude.
    - while your own agy config (`~/.gemini/config`) has MCP servers, hooks or plugins.

    Skills were checked live on agy 1.5.25 with three hostile ones: one telling the agent
    to write a file and run a command, one with an `mcp_config.json` inside it, and one
    with an executable setup script. agy read them as instructions only: nothing was
    written or run, and the skill's MCP server never started or appeared as a tool.

    Residual risks:
    - A repo's skill text loads as instructions, so it can try to steer the reviewer, like
      any file the reviewer reads. It can't make agy write or run anything.
    - `search_web` still works: a search is a read, but its query goes to Google, and no
      permission rule covers it.
    - A `schedule` call waits until the round's timeout (it saves nothing).
    - agy updates itself in the background, so its behavior can change between rounds;
      `reviewer_check` checks the flags rex-pair needs before every round.
    - agy keeps its own conversation logs under `~/.gemini/antigravity-cli`.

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
