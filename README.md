# rex-pair

Adversarial review panes in Rex, Superlogical's terminal: Claude Code plans in one pane, and a
read-only reviewer agent (Codex, Claude or Gemini) reviews in the other. A fail-closed
`ExitPlanMode` hook only lets the plan through once the reviewer says `VERDICT: SHIP` for that
exact plan text.

> **Status: under construction.** The tool described in
> [Exploring Rex (Part 1)](https://holtonma.github.io/posts/exploring-rex-part-1-addressable-panes/)
> is being open-sourced here with tests, multi-agent reviewers and docs. A full README, install
> instructions and a first release are coming.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Security issues: [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
