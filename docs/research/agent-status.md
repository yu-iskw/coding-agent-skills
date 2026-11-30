# Agent Observability Research and Feasibility Notes

This document records the feasibility gates, documented upstream contracts, scope isolation analysis, and verification status for the `agent-status` skill and collector.

See the [agent-status skill](../../skills/agent-status/SKILL.md) for the maintained operational instructions, [status-contract.md](../../skills/agent-status/references/status-contract.md) for the canonical CLI and JSON contract, [providers-p1-p2.md](../../skills/agent-status/references/providers-p1-p2.md) for P1/P2 provider gates, and [compatibility.md](../../skills/agent-status/references/compatibility.md) for current provider support.

## Live Verification Status (Blocker Notice)

Live CLI compatibility experiments against installed `claude`, `orca`, `agent-deck`, or `codex` binaries **have not been performed** in the implementation environment because:

1. None of `claude`, `orca`, `agent-deck`, or `codex` executables were installed on the implementation host.
2. External documentation domains (`code.claude.com`) were blocked by the environment's network egress policy.

Accordingly:

- The collector and test suite are implemented purely in **Bash + `jq` + Git + standard Unix utilities** (zero Python scripts).
- All fixtures under `tests/agent_status/fixtures/` are **synthetic** representations constructed from the documented RFC contract rather than captured from live tool installations.
- Every provider adapter (`claude-native`, `orca`, `agent-deck`, `codex-native`) enforces strict capability probing, scope gating, and allowlisted parsing, and MUST undergo live maintainer verification against real installed versions before advertising verified production compatibility.

## Upstream Interface Analysis

### Claude Code Native (`claude-native` — P0)

Documented reference: [Manage multiple agents with agent view](https://code.claude.com/docs/en/agent-view).

- **Candidate read commands**:
  - `claude agents --json --cwd <authorized-worktree>` (repo / workspace scope)
  - `claude agents --json --all --cwd <authorized-worktree>` (when `--include-finished` is requested)
  - `claude agents --json` / `claude agents --json --all` (only under explicit `--scope all-local`)
- **Documented JSON fields**: `cwd`, `kind`, `startedAt` (epoch milliseconds), `id`, `state`, `pid`, `status`, `waitingFor`, `sessionId`.
- **Non-mutation and safety gates**:
  - Never invoke plain `claude agents` without `--json` (may launch an interactive view depending on version).
  - Never invoke `claude attach`, `claude logs`, `claude stop`, `claude --resume`, `login`, or background launch commands.
  - Never scrape `~/.claude/jobs/`, transcripts, or internal supervisor files.
  - Probe `claude --version` and `claude agents --help` noninteractively first. Verify `--json` support, and in repo/workspace scope verify `--cwd` support; if `--cwd` is unavailable in the installed version, fail closed for repo/workspace scope with `scope_unresolved` / `unsupported_version` rather than silently running an unscoped query.

### Orca (`orca` — P1)

- **Candidate read commands**: `orca status --json`, `orca terminal list --worktree <selector> --json`, `orca orchestration task-list --json`, `orca orchestration worker-show --dispatch <id> --json`.
- **Safety & scope gates**: Validate local-only host scope (`--host local` / verified local runtime), filter out plain shell terminals lacking an agent-type signal, report omitted hosts explicitly (`partial` coverage), and treat terminal handles as runtime-scoped.

### Agent Deck (`agent-deck` — P1)

- **Candidate read commands**: `agent-deck list --json --no-archived` (and cached feed timestamp checks).
- **Safety & scope gates**: Refuse `repo`/`workspace` scope unless a verified provider-side filter is supported (`all-local` otherwise), allow disabling pane-derived observation, drop raw pane/transcript paths, enforce a 30s staleness threshold (`stale_observation`), and map generic `waiting` to `blocked`.

### Codex App Server (`codex-native` — P2)

- **Candidate JSON-RPC methods**: `thread/list` (`includeTurns: false`), `thread/loaded/list`, `thread/read` (`includeTurns: false`).
- **Safety & scope gates**: Only query an explicitly authorized already-running local endpoint; never start a second server, bypass auth, or call `thread/resume`, `thread/start`, `turn/start`, or `turn/interrupt`. Map `notLoaded` strictly to `unknown`, never `stopped`, `idle`, or `succeeded`.

### Unsupported CLI Adapters

- **Cursor, GitHub Copilot, Antigravity, Pi, fx, DeepSeek Harness**: Research only. Execution delegation adapters exist in `skills/*-cli/`, which does not imply a live observability contract.

## Scope and Identity Design Decisions

1. **Git repository identity**: Determined via `git rev-parse --show-toplevel`, `git rev-parse --path-format=absolute --git-common-dir`, and `git worktree list --porcelain -z` (with `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`, `GIT_OBJECT_DIRECTORY`, `GIT_ALTERNATE_OBJECT_DIRECTORIES`, and `GIT_COMMON_DIR` cleared when resolving a target directory, without overriding `safe.directory` or performing network/hook operations). Linked worktrees sharing the same canonical `git-common-dir` belong to the same repository; independent clones of the same remote or nested repositories with a different `git-common-dir` are excluded.
2. **Non-Git workspace scope**: Canonical path resolution (`realpath -e` / `cd -P`) with component-boundary containment (`$path == "$root" || $path == "$root"/*`) rather than string prefix matching.
3. **Separate status dimensions**: `session_status`, `process_status`, `execution_outcome`, `task_status`, and `deliverable_status` are strictly decoupled. `startedAt` is never treated as `last_activity_at`. Idle or stopped states never imply task completion or verified deliverables.
4. **Data minimization & untrusted output**: Only allowlisted metadata fields are extracted via `jq`. Titles, prompts, command lines, transcripts, credential files, git remotes, and raw provider stderr are excluded. Display strings (`branch`, `id`, `relative_path`) are sanitized against ANSI escapes, control characters, bidi overrides, and newlines.
