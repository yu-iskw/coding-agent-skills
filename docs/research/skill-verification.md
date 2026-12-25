# Skill Verification Ledger

Ground truth for the skills in `skills/`. One row per skill; `scripts/check_skills.py`
parses the table below (columns: Skill, Binary, Version verified, Verified against,
Checked, Status) and fails on missing or stale rows. Help snapshots captured from
installed binaries live in `docs/research/help/<skill>.txt` equivalents
(`claude-code.txt`, `codex.txt`, `cursor.txt`, `copilot.txt`, `antigravity.txt`, `pi.txt`).

The March 2026 notes in `docs/research/claude-code.md`, `docs/research/codex.md`, and
`docs/research/copilot-cli.md` are historical and superseded by this ledger.

| Skill                | Binary    | Version verified          | Verified against                                 | Checked    | Status      |
| :------------------- | :-------- | :------------------------ | :----------------------------------------------- | :--------- | :---------- |
| antigravity-cli      | `agy`     | 1.5.17                    | binary `--help`; headless docs; Terms of Service | 2026-12-25 | drift-fixed |
| claude-code-cli      | `claude`  | 2.1.358                   | binary `--help`; `claude auth status --help`     | 2026-12-25 | drift-fixed |
| codex-cli            | `codex`   | 0.180.0                   | binary `--help`; `codex exec --help`             | 2026-12-25 | drift-fixed |
| copilot-cli          | `copilot` | 1.0.25                    | binary `--help`; CLI command reference           | 2026-12-25 | drift-fixed |
| cursor-agent-cli     | `agent`   | 2026.12.15-99da7c2        | binary `--help`                                  | 2026-12-25 | drift-fixed |
| deepseek-harness-cli | `dsh`     | docs-only (not installed) | upstream `docs/cli-help.md` on `master`          | 2026-12-25 | drift-fixed |
| fx-agent-cli         | `fx`      | docs-only (not installed) | fx.sh docs (`fx ask`, CLI commands)              | 2026-12-25 | drift-fixed |
| pi-agent-cli         | `pi`      | 1.11.0                    | binary `--help`; `pi auth --help`                | 2026-12-25 | no-drift    |
| route-coding-task    | n/a       | n/a                       | cross-check against adapter rows above           | 2026-12-25 | no-drift    |
| setup-agent-routing  | n/a       | n/a                       | cross-check against adapter rows above           | 2026-12-25 | no-drift    |

Status values: `no-drift` (claims confirmed), `drift-fixed` (claims corrected this
pass), `docs-only` is recorded in "Version verified" when no binary is installed;
such rows are never upgraded to binary-verified without a captured snapshot.

## Per-tool findings, 2026-12-25

### antigravity-cli (`agy` 1.5.17) — drift-fixed

- Terms §6 re-read 2026-12-25: unmodified harness via ACP, subagent/tool calls,
  headless mode, and supported customization (MCP, skills, rules, hooks, plugins)
  is permitted; OAuth tokens in third-party software, runtime modification/raw-proxy
  use, and entitlement sharing are forbidden; enforcement is loss of Antigravity
  access. Matches the skill's gate summary.
- Drift: the gate told readers to run a native `status` check "listed in
  `agy --help`". `agy --help` (1.5.17) has no `status` subcommand (subcommands:
  `acp`, `agent(s)`, `changelog`, `models`, `mcp`, `plugin(s)`,
  `remote-control`, `update`). Fixed to concrete checks: version/help sanity,
  settings-file fields, and yes/no env checks.
- Note: `agy --help` now exposes native `--mode (accept-edits|auto|plan)`; tiers in
  the skill remain repository conventions layered on permission resources.

### claude-code-cli (`claude` 2.1.358) — drift-fixed

- Confirmed: `--print`, `--permission-mode` (`plan`, `acceptEdits`, `auto`,
  `manual`, `dontAsk`, `bypassPermissions`), `--tools`, `--disallowedTools`,
  `--safe-mode`, `--output-format`, `--model`; `claude auth status` exists with
  `--json` (default) and `--text`.
- Additive: `--permission-prompts none` makes print mode fail closed on prompts;
  documented next to the existing stop-and-report guidance.

### codex-cli (`codex` 0.180.0) — drift-fixed

- Confirmed: top-level `-a/--ask-for-approval` (`on-request`, `never`) before
  `exec`; `-s/--sandbox` (`read-only`, `workspace-write`, `danger-full-access`);
  `exec` flags `--ephemeral` and `--json`.
- Additive: `--approve-for-me` routes approvals through automatic review; skill
  now says not to substitute it for an absent approval path in routine delegation.

### copilot-cli (`copilot` 1.0.25) — drift-fixed

- Confirmed in `--help` and the command reference: `--available-tools`,
  `--excluded-tools`, `--allow-tool`, `--deny-tool`, `--prompt`, `--model`;
  tool kinds `view`, `edit`, `create`, `apply_patch` remain valid.
- Additive: assisted permissions (`--assisted-approval` non-interactively);
  skill now treats automatic approval escalation as outside routine delegation.

### cursor-agent-cli (`agent` 2026.12.15-99da7c2) — drift-fixed

- Confirmed: `--print`, `--mode` (`plan`, `ask`; default agent mode is implicit),
  `--sandbox enabled|disabled`, `--output-format`, `--model`, `--list-models`;
  `agent status|whoami` and a `models` subcommand exist.
- Additive: `--auto-review` auto-runs server-classified safe calls; added to the
  skill's keep-out list alongside `--force`/`--yolo`.

### deepseek-harness-cli (`dsh`, docs-only) — drift-fixed

- Upstream `docs/cli-help.md` (master, fetched 2026-12-25) confirms headless
  flags `--profile`, `--permission-mode <preset>`, `--approval-policy (ask|never)`,
  `--json`, `--session-id`, and `--dump-config` on the launcher.
- Additive: headless `--add-dir` documented in `references/cli-reference.md`.

### fx-agent-cli (`fx`, docs-only) — drift-fixed

- fx.sh docs (fetched 2026-12-25) confirm `fx ask --permission-mode (ask|auto|full-access)`,
  `--model`, `--provider`, `--provider-order`, `--provider-strict`, `fx models`,
  `fx status`, and `fx doctor`. `fx doctor` now takes a named area
  (for example `fx doctor auth`); bare `fx doctor` lists areas and exits 2.
  Skill qualified accordingly.

### pi-agent-cli (`pi` 1.11.0) — no-drift

- Confirmed: `-p/--prompt` style invocation via `-p`, `--tools` allowlist,
  `--no-tools`, `--no-extensions`, `--skill`, `--no-skills`, `--list-models`,
  `--provider` requires `--model`, `provider/model-id` form, and
  `pi auth check [--provider <provider>]` (exit 0/1/2).

### route-coding-task / setup-agent-routing — no-drift

- Adapter names, model/provider selector treatment, and policy format unaffected
  by the findings above; `.agents/coding-agent-routing.yaml` contract unchanged.

## How to re-verify

1. Run `scripts/check_skills.py --update-help` on a machine with the binaries
   installed to refresh `docs/research/help/` snapshots.
2. Re-fetch each row's "Verified against" sources; update drifted claims only.
3. Set the row's `Checked` date and `Status`, then run `scripts/check_skills.py`
   and `make validate`.
