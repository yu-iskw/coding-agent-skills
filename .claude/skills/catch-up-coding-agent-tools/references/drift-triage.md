# Drift triage

Use this when a refreshed snapshot differs from the committed one.

## Reading the diff

- Start with the `--version` output. A version jump with no flag changes is usually `no-drift`.
- Removed or renamed flags: if a skill cites the flag, `make check-skills` reports it. Remove or replace the citation.
- Flags moved under a subcommand: update the skill invocation. Consider adding that subcommand's `--help` to the capture list in `scripts/check_skills.py` so future drift is caught.
- New subcommands or flags the skill does not use: ignore them. Do not document the whole CLI surface in a skill.
- New permission, approval, or sandbox modes: treat as security-relevant. Update the capability tiers and keep-out list, and ask the user when the semantics are unclear.
- Auth changes: check the skill's account and terms gate before touching auth guidance.

## Decision rules

- Edit skills to match the binary, never the other way around. Do not weaken a skill's permission guidance to match new tool defaults.
- Keep automatic-approval surfaces (for example auto-approve or auto-review modes) out of routine delegation guidance.
- When `--help` alone cannot settle what a flag does, stop and ask the user instead of guessing.

## Per-tool watchouts

- **antigravity-cli**: the Terms section 6 gate is enforced by `scripts/check_auth_guards.sh`. Keep the dated-check wording; re-read the terms page before changing the date.
- **codex-cli**: approval and sandbox flags are top-level and must precede `exec`. `exec` flags such as `--ephemeral` and `--json` are captured separately.
- **copilot-cli**: assisted approval is a keep-out surface for routine delegation.
- **cursor-agent-cli**: the binary is `agent` (mise installs `cursor-agent`; the image symlinks it). `--auto-review` is a keep-out surface.
- **claude-code-cli**: `--permission-prompts none` gives fail-closed print mode; keep it documented next to the stop-and-report guidance.
- **fx-agent-cli**: snapshot-only. `fx doctor` needs a named area; bare `fx doctor` lists areas and exits non-zero.
- **deepseek-harness-cli**: snapshot-only, and only launcher help is captured. Headless profile flags still rely on upstream docs until `dsh --profile headless --help` is captured.
- **pi-agent-cli**: `pi auth check` exit codes (0, 1, 2) are part of the preflight contract; do not simplify them away.

## Capture noise

Snapshots sometimes contain environment warnings (`mise WARN`, codex `CODEX_HOME` warnings while `HOME` is under `/tmp`). These are not CLI help text:

- Never copy them into skills.
- Report them as capture-environment noise.
- Fix the capture environment in `docker/agent-tools/` or the capture commands in `scripts/check_skills.py`. Never hand-edit a snapshot to remove them.
