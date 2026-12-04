# Usage Examples for antigravity-cli

This reference shows how to apply least privilege when using Google Antigravity CLI (`agy`). The tiers are conventions of this repository; Antigravity itself evaluates fine-grained `allow`, `ask`, and `deny` resource rules.

**Before any example:** pass the [Account and terms gate](../SKILL.md#account-and-terms-gate-required-before-any-delegated-run) in `SKILL.md` and classify the run as attended or unattended. Attended, ordinary-volume runs may use a personal Google login. Unattended or high-volume runs (loops, cron jobs, queues, CI) need Gemini API key, Google Cloud ADC, or Gemini Enterprise auth.

## Tier 0: Analysis

**Intent**: Review a repository without changing files or running commands.

Keep workspace reads available while denying mutation and command execution for the task. A restrictive policy may include rules such as:

```json
{
  "permissions": {
    "deny": [
      "write_file(*)",
      "command(*)",
      "mcp(*)",
      "execute_url(*)",
      "unsandboxed(*)"
    ]
  }
}
```

After verifying that the effective rules cover the task, run one attended, headless review. Use `--sandbox` and `--print-timeout 15m`:

```bash
agy --prompt "Review the parser and identify untested edge cases." --output-format json --sandbox --print-timeout 15m
```

For a scheduled or repeated review, use the same command only with API-key, ADC, or Enterprise auth.

Check the result status and stderr for any skipped operations. Use an isolated workspace when the native rules cannot enforce the required file or integration scope.

## Tier 1: Workspace Development

**Intent**: Implement a code or documentation change while keeping process execution and external side effects gated.

Antigravity normally auto-allows reads and writes inside the active workspace, while unconfigured commands and other sensitive operations fall back to Ask. Preserve that boundary unless the task requires more.

Prompt example:

> Update the README and implementation for the requested feature. Do not run package-manager, Git mutation, network, or deployment commands without approval.

## Tier 2: Controlled Autonomous Execution

**Intent**: Implement a change and autonomously run a bounded validation set. **Auth**: an attended run may use a personal Google login. An unattended run needs API-key, ADC, or Enterprise auth.

Prefer explicit command patterns rather than a blanket command wildcard. For a Node.js project, for example:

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

Prompt example:

> Implement the requested change. Run only the allowed formatter, lint, build, and test commands necessary to validate it. Do not push, publish, deploy, or alter credentials.

## MCP and Web Actuation

Treat MCP mutations and browser/web actuation as separate capabilities from ordinary repository editing. Keep them on Ask or Deny unless required.

Examples of high-impact resources that should normally remain gated:

```text
mcp(database/execute_mutation)
execute_url(example.com)
unsandboxed(git push)
```

## Permission Precedence Pitfall

Antigravity evaluates conflicting rules using:

```text
deny > ask > allow
```

Therefore a broad rule such as `ask: ["command(*)"]` will still require approval even if a narrower command is also placed in `allow`. Design the policy deliberately instead of assuming the narrow allow rule wins.

## Migration Example from Gemini CLI

Do not convert this old pattern:

```text
Gemini CLI "yolo" -> allow everything in Antigravity
```

Instead enumerate the actual operations required by the task, allow only those operations, keep dangerous capabilities denied, and let remaining sensitive operations fall back to Ask.
