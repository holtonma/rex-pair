# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- Project scaffolding: MIT license, lint (shellcheck, shfmt, home-path and secret checks),
  pinned bats test setup, pre-commit hook, CI on macOS (bash 3.2) and Linux.
- The original `codex-review` v5 imported unchanged as `legacy/codex-review`, with
  characterization tests that pin its behavior: the full ExitPlanMode gate matrix, review
  rounds and session resume, verdict parsing, timeouts and process-group cleanup, crash
  recovery and `--stop`, locks, diff audits, input validation, and install/uninstall. A mock
  Codex CLI (`test/fixtures/bin/codex`) drives them without network or credentials.
