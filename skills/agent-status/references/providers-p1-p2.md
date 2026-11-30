# Provider Reference: P1 and P2 Adapters (`orca`, `agent-deck`, `codex-native`)

All three adapters are implemented in Bash + `jq` and verified offline against synthetic fixtures. Live upstream verification against installed binaries remains gated until maintainer testing records pinned versions and captured real fixtures.

## 1. Orca (`orca` — P1)

### Orca Discovery and Probing

1. Check trusted `orca` binary on sanitized `PATH`.
2. Probe `orca --version`, `orca status --help`, and `orca terminal list --help` under bounded timeout and closed `stdin`.
3. Run `orca status --json` (using `--host local` when supported) and verify the returned runtime is running and local-only (rejecting implicit remote/SSH host polling with `unverified_host_scope`).

### Orca Observation Commands and Mapping

- `orca terminal list --worktree <authorized-root> --json` (in `repo`/`workspace` scope, or `--host local` / unfiltered in `all-local` when authorized).
- Optional task/worker correlation when explicitly supported: `orca orchestration task-list --json` and `orca orchestration worker-show --dispatch <id> --json` (disabled in `repo` scope if runtime-global leakage cannot be prevented).
- **Non-agent filtering**: Plain shell terminals without an explicit agent-type signal (such as `agent`, `agentType`, or `kind` identifying a coding agent) are ignored rather than misclassified as coding agents.
- **Omitted hosts**: When `orca status --json` or terminal output indicates omitted/remote hosts, report `partial` coverage (`unverified_host_scope`) and never poll remote hosts.
- **Runtime handles**: Terminal IDs are runtime-scoped (`terminal_id` kind) and include runtime/host namespace; never treat a missing terminal or worktree comment as deliverable verification.

## 2. Agent Deck (`agent-deck` — P1)

### Agent Deck Discovery and Probing

1. Check trusted `agent-deck` binary on sanitized `PATH`.
2. Probe `agent-deck --version` and `agent-deck list --help`.
3. Verify scope enforcement: if `agent-deck list --help` does not advertise a verified repository/worktree filter, reject `repo`/`workspace` scope with `not_authorized` / `scope_unresolved` (`not_authorized` status) rather than running an unscoped query. Allow `all-local` when explicitly selected.
4. Respect pane-capture opt-out (`AGENT_STATUS_ALLOW_PANE_DERIVED=0` disables live `agent-deck list` if pane-derived observation is disallowed).

### Agent Deck Observation Commands and Mapping

- Live query: `agent-deck list --json --no-archived` (plus verified cached mode when explicitly selected).
- **Allowlisted fields**: `id`, `sessionId`/`nativeSessionId`, `agent`/`tool`, `cwd`/`path`, `branch`, `status`, `substate`, `statusSource`/`status_source`, `observedAt`/`updatedAt`, `archived`. Raw pane output, transcript paths, titles, and conversation bodies are dropped.
- **Freshness**: Compare `observedAt` / `updatedAt` against the collection timestamp. Observations older than `30` seconds are marked `freshness: "stale"` and emit `stale_observation`. Cached `idle` never implies `execution.outcome = "succeeded"`.
- **State normalization**: Generic `waiting` maps to `session_status: "blocked"` unless an explicit verified reason supports `waiting_for_approval` or `waiting_for_input`.

## 3. Codex App Server (`codex-native` — P2)

### Codex Discovery and Probing

1. Check trusted `codex` binary on sanitized `PATH`.
2. Probe `codex --version` and `codex app-server --help`. Verify whether an explicitly authorized, already-running local Codex App Server transport/endpoint is configured (for example, `codex app-server --observe-json` in a synthetic/future read-only client harness or a verified local app-server interface).
3. Never start a second server, attach to unverified private sockets, contact remote URLs, or call mutating JSON-RPC methods (`thread/resume`, `thread/start`, `turn/start`, `turn/interrupt`, archive/delete, or approval responses).
4. When no authorized running local endpoint is verifiable (or `--observe-json` is absent), return `unsupported` (`provider_not_implemented` when binary absent or unsupported, or `runtime_unavailable` when binary exists without an accessible authorized local runtime).

### Codex Observation RPCs and Mapping

- Allowlisted read-only JSON-RPC calls: `initialize` (read-only client info), `thread/list` (`includeTurns: false`), `thread/loaded/list`, and `thread/read` (`includeTurns: false`) with bounded pagination.
- **Scope filtering**: Apply repository/worktree verification on `cwd` before admitting rows; omit previews and titles.
- **State normalization**:
  - `notLoaded` -> `session_status: "unknown"`, `process_status: "unknown"` (never `stopped`, `idle`, or `succeeded`).
  - `idle` -> `session_status: "idle"`, `process_status: "alive"`.
  - `systemError` -> `session_status: "error"`, `execution.outcome: "failed"`.
  - `active` + `waitingOnApproval: true` -> `session_status: "waiting_for_approval"`.
  - `active` (without approval wait) -> `session_status: "running"`, `execution.outcome: "in_progress"`.
