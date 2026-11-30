# Agent Observability Compatibility Matrix

This matrix distinguishes **host compatibility** (where `agent-status` can be invoked) from **provider observability** (which target coding agents can actually be inspected).

## Prerequisites

- **Runtime**: `bash` 4.0+ and `jq` 1.6+ (pure shell collector; no Python, `pip`, or `uv` runtime required).
- **Repository scope**: Local `git` CLI (`git rev-parse`, `git worktree list --porcelain -z`).
- **Platforms**: Designed and unit-tested for Linux and macOS; Windows/WSL/containers are separate execution namespaces and not yet verified.

## Provider Support Matrix

| Provider ID        | Target Agent / Manager                                 | Support Status                           | Scopes                                                                       | Tested Version                            | Notes and Exclusions                                                                                                                                                                                     |
| ------------------ | ------------------------------------------------------ | ---------------------------------------- | ---------------------------------------------------------------------------- | ----------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `claude-native`    | Claude Code                                            | Implemented (pending live CLI gate)      | `repo`, `workspace`, `all-local`                                             | Synthetic fixtures only (`v1.0` contract) | Uses `claude agents --json`. Visibility limited to active native config dir; live installed CLI verification pending.                                                                                    |
| `orca`             | Orca                                                   | Implemented (pending live CLI gate)      | `repo`, `workspace`, `all-local`                                             | Synthetic fixtures only (`v1.0` contract) | Uses `orca status --json` and `orca terminal list --worktree <selector> --json` with local-host verification; live CLI verification pending.                                                             |
| `agent-deck`       | Agent Deck                                             | Implemented (pending live CLI gate)      | `all-local` (and `repo`/`workspace` only if provider-side filter verified)   | Synthetic fixtures only (`v1.0` contract) | Uses `agent-deck list --json --no-archived`; enforces 30s staleness threshold and excludes pane content; live CLI verification pending.                                                                  |
| `codex-native`     | OpenAI Codex (App Server)                              | Implemented (pending live endpoint gate) | `repo`, `workspace`, `all-local` (when authorized running endpoint verified) | Synthetic fixtures only (`v1.0` contract) | Read-only JSON-RPC against an already-running authorized endpoint (`thread/list`, `thread/loaded/list`, `thread/read`); reports `unsupported`/`runtime_unavailable` without an authorized live endpoint. |
| Other CLI adapters | Cursor, Copilot, Antigravity, Pi, fx, DeepSeek Harness | Unsupported                              | `none`                                                                       | N/A                                       | Execution adapters in `skills/*-cli/` do not provide verified live observability contracts.                                                                                                              |

## Reporting Rules for Coverage Gaps

When an operator asks about unsupported or unverified agents (for example, Cursor or Copilot sessions, or when no live CLI/endpoint is available):

1. Report the explicit `not_installed`, `unavailable`, or `unsupported` entry from the collector output.
2. Never fabricate an empty fleet (`"no agents are running"`) when coverage is `partial` or `unavailable`.
3. Never scrape transcripts, tmux buffers, or process lists as an undocumented fallback.
