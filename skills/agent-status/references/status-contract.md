# Agent Status CLI and Output Contract (`v1.0`)

## CLI Invocation

Run from the installed skill directory (not from an arbitrary project module path):

```bash
bash /path/to/skills/agent-status/scripts/agent_status.sh [OPTIONS]
```

### Runtime Prerequisites

- `bash` 4.0+ (5.x supported on Linux/macOS)
- `jq` 1.6+ (for strict JSON parsing, allowlisting, merging, and schema-compliant rendering)
- `git` CLI (`git rev-parse`, `git worktree list`) for `repo` scope
- Standard POSIX/GNU utilities (`timeout`, `realpath` or `cd -P`, `mktemp`, `date`)

No Python runtime, `pip`, or `uv` installation is required to run the collector or its offline test suite.

### Supported Flags

| Flag                                 | Default          | Contract                                                                                                                                                                                                                          |
| ------------------------------------ | ---------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `--scope {repo,workspace,all-local}` | `repo`           | `repo`: current Git repo and linked worktrees; fails with exit `2` when not inside a Git repo. `workspace`: canonical directory containment. `all-local`: explicit user opt-in for current local user/config across repositories. |
| `--provider NAME`                    | default adapters | Repeatable allowlisted provider filter (`claude-native`, `orca`, `agent-deck`, `codex-native`). Unknown provider names exit `2`.                                                                                                  |
| `--include-finished`                 | `false`          | Request explicitly retained terminal observations when supported by the provider; never triggers transcript/history scraping.                                                                                                     |
| `--needs-attention`                  | `false`          | Filter returned sessions to `waiting_for_approval`, `waiting_for_input`, `blocked`, or `error`. Provider errors/diagnostics remain in the envelope.                                                                               |
| `--session ID`                       | `null`           | Exact match against canonical `id` or qualified identity (`<provider>:<native-id>`). No fuzzy matching. Incompatible with `--capabilities`.                                                                                       |
| `--format {json,text}`               | `json`           | `json` emits one canonical JSON object matching `assets/status-v1.schema.json`. `text` emits a sanitized summary.                                                                                                                 |
| `--timeout SECONDS`                  | `15`             | Overall monotonic budget (`1..60`); per-provider cap `5` seconds subject to remaining budget.                                                                                                                                     |
| `--capabilities`                     | `false`          | Inspect compiled providers and trusted local executable discovery without querying sessions, contacting remotes, or running models.                                                                                               |
| `--cwd PATH`                         | current dir      | Target working directory used to resolve `repo` or `workspace` scope.                                                                                                                                                             |

Incompatible flags (such as `--capabilities` with `--session`, `--needs-attention`, or `--include-finished`) fail with exit code `2`.

## Exit Codes

| Code | Meaning                                                                                                                           |
| ---- | --------------------------------------------------------------------------------------------------------------------------------- |
| `0`  | At least one usable provider responded (or `--capabilities` succeeded), possibly with partial coverage or zero matching sessions. |
| `1`  | No usable provider could produce trustworthy coverage, or an unexpected collector failure occurred.                               |
| `2`  | Invalid arguments, unknown `--provider`, incompatible flags, or unresolved/unauthorized scope.                                    |
| `3`  | `--session ID` was not observed or was ambiguous within usable coverage.                                                          |

In `--format json`, operational errors (`1`, `2`, `3`) emit exactly one valid JSON envelope on `stdout`. CLI argument-parser errors emit usage text to `stderr` and exit `2`.

## Separate Status Dimensions

- `session_status`: Observed runtime lifecycle (`running`, `idle`, `waiting_for_approval`, `waiting_for_input`, `blocked`, `stopped`, `error`, `unknown`).
- `process_status`: Process evidence (`alive`, `exited`, `unknown`).
- `execution.outcome`: Outcome of a specific native execution/turn (`pending`, `in_progress`, `succeeded`, `failed`, `cancelled`, `unknown`).
- `task.status`: Correlated external task state (`unknown` unless explicitly correlated).
- `deliverable_status`: Independent verification state (`unknown` in `v1`; never inferred from `idle`, `stopped`, or `succeeded`).

## Coverage and Diagnostics

- `coverage = "complete"` requires exhaustive observations from all selected eligible providers within the requested scope and zero exclusions/truncations.
- `coverage = "partial"` applies whenever any selected provider is `partial`, `not_installed`, `unsupported`, `not_authorized`, `unavailable`, `timeout`, or `error`, or when results are truncated.
- `coverage = "unavailable"` applies when no selected eligible provider produced a usable result.
- Diagnostics use fixed enum codes (`scope_unresolved`, `provider_not_implemented`, `unsupported_version`, `runtime_unavailable`, `unverified_host_scope`, `invalid_response`, `unknown_native_state`, `stale_observation`, `conflicting_evidence`, `identity_ambiguous`, `session_not_observed`, `output_limit`, `deadline_exceeded`, `not_authorized`, `execution_error`) with sanitized, non-secret messages.
