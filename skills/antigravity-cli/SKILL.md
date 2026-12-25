---
name: antigravity-cli
description: Executes coding, review, research, and automation tasks using Google Antigravity CLI (`agy`). Attended runs work on a personal Google login; unattended or high-volume runs require Gemini API key, Google Cloud ADC, or Gemini Enterprise auth. Uses native fine-grained permission rules.
---

# antigravity-cli

## Purpose

Use this skill to perform coding, review, research, or automation tasks with Google Antigravity CLI (`agy`). Antigravity is the successor to Gemini CLI for consumer workflows and has a different security model; do not translate Gemini CLI `plan`, `auto_edit`, or `yolo` behavior mechanically.

Antigravity represents sensitive operations as permission resources such as `read_file(...)`, `write_file(...)`, `command(...)`, `read_url(...)`, `execute_url(...)`, `mcp(...)`, and `unsandboxed(...)` and evaluates configured rules using `deny > ask > allow` precedence.

## Account and terms gate (required before any delegated run)

Google's [Antigravity Terms §6](https://antigravity.google/terms) and [Antigravity FAQ](https://antigravity.google/docs/faq/), checked 2026-12-25, permit the unmodified Antigravity harness to be used through ACP, as a tool or subagent called from another harness, in headless `agy -p` runs, and with custom agents, MCP, skills, rules, hooks, and plugins. The same terms forbid:

- using Antigravity OAuth tokens in third-party software;
- running a modified runtime, or using the harness as a raw model proxy;
- sharing, pooling, or reselling entitlements.

Enforcement is loss of Antigravity access, not loss of the Google account.

Classify every delegated run before it starts:

- **Attended:** a person starts the run, supervises the session that calls `agy`, and reviews the result. Volume is ordinary: occasional single tasks, not batches or repeated runs.
- **Unattended or high-volume:** any run without a person supervising it, such as loops, cron jobs, queues, CI, or always-on routing, and any batch or repeated volume.

### Attended runs

Attended, ordinary-volume `agy -p` calls made by an agent (Claude Code, Codex, or Cursor) are allowed on a personal Google login (Google AI Free, Google AI Pro, or Google AI Ultra) when the `agy` binary is unmodified. Run the preflight checks below first.

### Unattended or high-volume runs

These runs require one of these auth modes ([install guide](https://antigravity.google/docs/install)):

- **(a) Gemini API key:** `"modelProvider": "gemini"` in `~/.gemini/antigravity-cli/settings.json` **and** `GEMINI_API_KEY` exported. The key alone does nothing.
- **(b) Google Cloud ADC:** `AGY_ADC_AUTH=true`.
- **(c) Gemini Enterprise or pay-as-you-go business sign-in,** confirmed by the user.

This split is this repository's conservative policy. It is not a rule quoted from Google.

### Gate checks

Run these checks without printing secrets. Report only yes or no for the key.

- Confirm the installed binary is sane (`agy --version`, `agy --help`) and read the effective settings. `agy --help` has no `status` subcommand (verified against 1.5.17); headless runs use credentials cached from an interactive `agy` session, and an unauthenticated non-interactive run exits with an authentication error.
- Attended runs: proceed when the binary checks pass and the effective settings match the authorized scope.
- Unattended or high-volume runs: pass only if `modelProvider` equals `gemini` and `GEMINI_API_KEY` is non-empty; or `AGY_ADC_AUTH=true`; or the user has explicitly confirmed an Enterprise or business account.
- If an unattended run does not pass, or the account type is unknown, **stop and report the blocker.** Do not run `agy`, and do not fall back to OAuth. Offer the user one of these options: switch to API-key mode, run `agy` interactively themselves, ask for an attended run, or pick another target.

### Never

- **Never** reuse, copy, or extract Antigravity OAuth tokens or keyring entries in other tools.
- **Never** modify, patch, or wrap `agy`, or use it as a raw model proxy.
- **Never** pool, share, or rotate Antigravity accounts to dodge quotas.
- **Never** pass `--dangerously-skip-permissions`.

## Preflight

Check the installed `agy` version and `agy --help` against the [headless reference](https://antigravity.google/docs/cli/headless/) and [permission rules](https://antigravity.google/docs/cli-permissions). Pass the Account and terms gate, then confirm the effective settings. Preserve native model selection unless the user requests an eligible model. Use `--model "<model>"` only with a verified headless model ID. `agy --help` exposes native `--mode accept-edits|auto|plan` and a `models` subcommand; native modes do not replace the permission-resource tiers below.

## Capability Profiles

These profiles are repository conventions, not Antigravity-native mode names.

| Tier  | Profile                         | Intended capability                                                                                  | Typical tasks                                      |
| :---- | :------------------------------ | :--------------------------------------------------------------------------------------------------- | :------------------------------------------------- |
| **0** | Analysis                        | Workspace reading; mutation and external actuation blocked or gated                                  | Code review, audits, architecture analysis         |
| **1** | Workspace development           | Workspace reads/writes; commands, MCP, and web actuation gated                                       | Refactoring, documentation, implementation         |
| **2** | Controlled autonomous execution | Explicit allowlist for necessary commands or integrations; destructive/high-impact operations denied | Tests, builds, dependency work, bounded automation |

## Implementation Workflow

### 1. Analyze required actions

Classify the task by the resources it requires:

- File reads only -> Tier 0.
- Workspace file modifications -> Tier 1.
- Shell commands, MCP calls, web actuation, unsandboxed execution, or other high-impact operations -> Tier 2.

Use the least capable profile that can complete the task.

### 2. Inspect the effective permission boundary

Antigravity permissions are configured in the user's Antigravity CLI settings. Unconfigured workspace reads/writes are normally auto-allowed; web browsing and other unconfigured sensitive actions normally fall back to Ask.

Before launching any scoped task, ensure the effective policy matches it. An analysis request requires explicit enforcement against writes because workspace writes may be allowed by default. Restrict MCP, shell, and browser or network capabilities to the authorized scope. Remember that broader `ask` or `deny` rules can override narrower `allow` rules because precedence is `deny > ask > allow`.

### 3. Prefer explicit resource policies

For controlled automation, prefer narrowly scoped rules. For example:

```json
{
  "permissions": {
    "allow": [
      "command(git status)",
      "command(git diff)",
      "command(npm run (build|lint|test))"
    ],
    "deny": [
      "command(rm -rf)",
      "command(sudo)",
      "write_file(.git/)",
      "write_file(/home/user/.ssh)"
    ]
  }
}
```

Treat this as an example, not a universal policy. Adapt targets to the repository, platform, package manager, and exact task.

### 4. Execute

Run the command below only after the Account and terms gate passes. In an authorized workspace with verified policy, run one headless task. Use `--sandbox` and `--print-timeout 15m` on headless calls:

```bash
agy --prompt "Explain how the parser handles invalid input." --output-format json --sandbox --print-timeout 15m
```

Check both the JSON status and stderr. Headless mode can skip an action requiring approval and still exit successfully. Use `agy` and `/permissions` to inspect rules and handle approvals interactively when needed.

For autonomous execution, make the requested scope explicit in the prompt: files that may change, commands that may run, validation criteria, and operations that must not occur.

### 5. Validate

After execution:

1. Review changed files and generated artifacts.
2. Review commands or external actions that were performed.
3. Run the minimum required validation.
4. Report unresolved risks or permission requests that were denied.
5. Do not broaden permissions unless the narrower policy demonstrably blocks required work.

## Security Rules

- **ALWAYS** prefer narrowly scoped permission resources over global wildcards.
- **ALWAYS** remember permission precedence: `deny > ask > allow`.
- **DO NOT** reproduce Gemini CLI's `--yolo` mental model as a blanket Antigravity policy.
- **DO NOT** broadly allow `command(*)`, `write_file(*)`, `mcp(*)`, `execute_url(*)`, or `unsandboxed(*)` merely for convenience.
- **NEVER** run `agy` unattended (loops, cron jobs, queues, or CI) on a personal Google login.
- **NEVER** pool, share, or rotate Antigravity accounts to dodge quotas.
- **NEVER** read, copy, or reuse Antigravity OAuth tokens or keyring entries.
- **NEVER** pass `--dangerously-skip-permissions`.
- **KEEP** destructive commands, sensitive credential paths, and privileged operations denied unless the task explicitly and legitimately requires them.
- **GATE** MCP mutations, browser actuation, network side effects, and unsandboxed execution according to their impact.
- **REVIEW** diffs and validation output before treating the task as complete.

## Gemini CLI compatibility

Antigravity has its own permission resources. Use this adapter only for `agy` and consult [Gemini CLI's separate headless reference](https://geminicli.com/docs/cli/headless/) for `gemini`.

## Examples

Refer to [references/usage-examples.md](./references/usage-examples.md) for concrete scenarios.
