---
name: catch-up-coding-agent-tools
description: Refreshes coding-agent CLI help snapshots from the pinned Docker image and updates the adapter skills in skills/ plus the verification ledger to match. Use when the user asks to catch up with the latest coding agent CLI changes, check or fix skill drift, refresh help snapshots, or re-verify a specific adapter (claude-code-cli, codex-cli, copilot-cli, cursor-agent-cli, antigravity-cli, pi-agent-cli, fx-agent-cli, deepseek-harness-cli) against its current binary.
compatibility: Requires Docker and make. Network is needed only to build the image or bump tool pins.
---

# Catch up coding agent tools

Bring the adapter skills in `skills/` back in sync with the coding-agent CLIs they describe. Ground truth is the `--version` and `--help` output captured inside the pinned maintainer image (`docker/agent-tools/`), not vendor docs or memory.

Accept an optional subset of adapter skill names. Default to all eight adapters. Snapshots always refresh together; limit edits to the named subset and report other diffs as pending.

## Workflow

1. Refresh the help snapshots in the container:

   ```bash
   make agent-tools-help
   ```

   - This builds `coding-agent-tools:local` first if needed. The first build needs network and takes minutes; later runs are cached.
   - Runtime uses no network and no credentials. The repo is mounted read-only; only `docs/research/help/` is writable.
   - Capture is limited to `--version` and `--help` commands (`SNAPSHOTS` in `scripts/check_skills.py`, plus the fx/dsh loop in `docker/agent-tools/capture-help.sh`). Never run login, auth, or task commands inside the image.
   - If the run fails on a missing binary or a non-zero `--help`, fix the image or pins first. Do not hand-edit snapshots.

2. Only when the user asks for newer tools, bump the pins, then repeat step 1:

   ```bash
   cd docker/agent-tools && mise lock --bump --minimum-release-age 7d
   make agent-tools-image
   ```

   `mise lock` keeps the 7-day cooldown. The Dockerfile `ARG` pins (mise, fx, cursor-agent) are manual; see [the pin sources](references/ledger-and-snapshots.md).

3. Read the snapshot diff:

   ```bash
   git diff -- docs/research/help/
   git status --short docs/research/help/
   ```

   - The first `--version` output in each file gives the old and new tool versions.
   - Note added, removed, or renamed subcommands and flags. Ignore date-only changes.
   - Treat `mise WARN`, `ERROR`, or `WARNING:` lines inside a snapshot as capture-environment noise. Report them; never copy them into skills.

4. Run the offline checker and read its errors:

   ```bash
   make check-skills
   ```

   It lists flags cited by skills that no longer appear in the snapshots, plus ledger and link problems. Fix these errors first.

5. Update the affected skills.
   - Edit `skills/<tool>/SKILL.md` and its `references/` files where they cite stale commands, subcommands, or flags.
   - Add new flags or subcommands only where the skill workflow actually uses them. Do not paste whole `--help` output into a skill.
   - Preserve each adapter's native permission and approval model. Keep automatic-approval surfaces out of routine delegation.
   - Respect `scripts/check_auth_guards.sh`: the antigravity-cli terms gate must keep its dated-check wording. Re-read the linked terms before changing the date.
   - If a new flag's semantics are unclear from `--help` alone, stop and ask the user. Do not guess.

6. Update the verification ledger in `docs/research/skill-verification.md`. Follow [the ledger format](references/ledger-and-snapshots.md):
   - Set `Version verified` to the captured `--version` output.
   - Set `Checked` to the snapshot `# Captured:` date. Refresh and ledger edits must happen on the same local day or the checker fails.
   - Set `Status` to `drift-fixed` when claims changed, `no-drift` when confirmed unchanged. Keep `docs-only` only where no snapshot exists yet.

7. Verify everything:

   ```bash
   make validate
   ```

   Fix all errors. If you changed the capture environment or pins, repeat steps 1 and 4.

8. Report per tool: old and new version, drift found, skill files changed, and open questions. If snapshots were refreshed but skills or the ledger were not updated, say so explicitly. Never leave a silent half-finished state.

## Guardrails

- Regenerate snapshots; never edit `docs/research/help/*.txt` by hand.
- Do not bump plugin versions or edit the README skill list or plugin manifests unless the skill set itself changes. The checker enforces that sync.
- Do not commit or push unless the user asks.

## References

- [Ledger and snapshot map](references/ledger-and-snapshots.md)
- [Drift triage](references/drift-triage.md)
