# Provider Reference: Claude Code Native (`claude-native`)

## Overview

The `claude-native` provider queries Claude Code's documented structured agent-view JSON command using a trusted `claude` executable discovered on sanitized `PATH` entries (never current-directory or repository-relative entries).

## Discovery and Probing

1. **Capabilities (`--capabilities`)**: Checks whether a trusted `claude` binary exists on `PATH` without executing it.
2. **Probe**: Runs noninteractive commands under a bounded deadline with closed `stdin` and `shell=False`:
   - `claude --version`
   - `claude agents --help`
3. **Gate checks**:
   - Confirm `claude agents --help` advertises `--json`.
   - For `repo` or `workspace` scope, confirm `claude agents --help` advertises `--cwd`. If `--cwd` is absent, disable `repo`/`workspace` collection with `unsupported_version` / `scope_unresolved` rather than running an unscoped query.
   - Confirm `--all` support before using it when `--include-finished` is requested; if unsupported, return partial coverage (`unsupported_version`).

## Observation Commands

- Scoped live query (one invocation per authorized worktree root, up to 20 roots):
  - `claude agents --json --cwd <authorized-root>`
- Scoped query with retained terminal outcomes (`--include-finished`):
  - `claude agents --json --all --cwd <authorized-root>`
- Explicit `all-local` scope (requires user authorization):
  - `claude agents --json` (or with `--all` when `--include-finished`)

Never invoke plain `claude agents` without `--json`, `claude attach`, `claude logs`, `claude stop`, or `claude --resume`.

## Allowlisted Input Fields

Only the following fields are read from each JSON row; unknown additive fields are ignored, and sensitive metadata (titles, prompts, command lines, transcripts) is discarded:

- `id` (short background ID)
- `sessionId` (native Claude session ID, when present)
- `cwd` (reported working directory, verified against authorized roots)
- `kind` (session kind)
- `state` (lifecycle state: `working`, `blocked`, `done`, `failed`, `stopped`)
- `status` (activity status: `busy`, `idle`, `waiting`)
- `waitingFor` (blocking reason: `permission prompt`, `sandbox request`, `input needed`, `worker request`, `dialog open`, etc.)
- `pid` (integer process ID, used only as corroborating evidence—never sole identity)
- `startedAt` (Unix epoch milliseconds; mapped to `started_at`, never `last_activity_at`)

## Normalization Mapping

| Native evidence                                         | `session_status`       | `process_status`                              | `execution.outcome` | `waiting_reason`        |
| ------------------------------------------------------- | ---------------------- | --------------------------------------------- | ------------------- | ----------------------- |
| `state=working` or live `status=busy`                   | `running`              | `alive` (when live)                           | `in_progress`       | `null`                  |
| `state=blocked`, `waitingFor=permission prompt`         | `waiting_for_approval` | `alive`                                       | `in_progress`       | `permission_prompt`     |
| `state=blocked`, `waitingFor=sandbox request`           | `waiting_for_approval` | `alive`                                       | `in_progress`       | `sandbox_request`       |
| `state=blocked`, `waitingFor=input needed`              | `waiting_for_input`    | `alive`                                       | `in_progress`       | `input_needed`          |
| `state=blocked`, `waitingFor=worker request`            | `blocked`              | `alive`                                       | `unknown`           | `worker_request`        |
| `state=blocked`, `waitingFor=dialog open`               | `blocked`              | `alive`                                       | `unknown`           | `dialog_open`           |
| `state=blocked`, other/missing `waitingFor`             | `blocked`              | `alive`                                       | `unknown`           | `other` or `null`       |
| `status=waiting` (without stronger `state`)             | `blocked`              | `alive`                                       | `unknown`           | mapped reason or `null` |
| `status=idle` (without `state=done`/`failed`/`stopped`) | `idle`                 | `alive`                                       | `unknown`           | `null`                  |
| `state=done` + `status=idle`/`busy` or live `pid`       | `idle`                 | `alive`                                       | `succeeded`         | `null`                  |
| `state=done` + `pid=null` (no live indicator)           | `unknown`              | `unknown`                                     | `succeeded`         | `null`                  |
| `state=failed`                                          | `error`                | from status/pid                               | `failed`            | `null`                  |
| `state=stopped`                                         | `stopped`              | `exited` if no live status/pid else `unknown` | `unknown`           | `null`                  |
| Unknown enum or contradiction                           | `unknown`              | `unknown`                                     | `unknown`           | `null`                  |

## Known Limitations

- Visibility is bounded by the user's current active Claude Code config directory (`CLAUDE_CONFIG_DIR` or default `~/.claude`). Separate config profiles, isolated containers, and unattached subagents may not appear.
- Live compatibility against installed upstream `claude` releases has not yet been verified in CI; current tests use synthetic fixtures.
