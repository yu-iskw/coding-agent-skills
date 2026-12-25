#!/usr/bin/env python3
"""Offline drift check for the coding-agent skills in this repo.

Verifies, without network access or installed agent binaries:
- every skill under skills/ has a row in docs/research/skill-verification.md
  with a valid Checked date (stale past warn-days warns; --strict fails);
- SKILL.md frontmatter `name` matches its directory and a description exists;
- relative markdown links in skill files resolve to existing files;
- the skill set agrees across the ledger, the README skills list, and the
  two plugin manifests (versions and keywords must match each other);
- every --flag cited in a skill with a captured help snapshot still appears
  in that snapshot (docs/research/help/<tool>.txt).

Run via `make agent-tools-help` (pinned container), or --update-help on a machine
with the agent binaries installed, to refresh snapshots.
Exit code 1 on any failure.
"""

import argparse
import json
import re
import subprocess  # nosec B404 -- only used with hardcoded argv lists in update_help
import sys
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SKILLS_DIR = ROOT / "skills"
LEDGER = ROOT / "docs" / "research" / "skill-verification.md"
HELP_DIR = ROOT / "docs" / "research" / "help"
README = ROOT / "README.md"
MANIFESTS = [ROOT / ".claude-plugin" / "plugin.json", ROOT / ".codex-plugin" / "plugin.json"]

# skill -> (snapshot filename, capture argv list, allowlisted cited flags)
# Allowlisted flags are cited only as things NOT to do (e.g. Gemini's --yolo).
SNAPSHOTS = {
    "claude-code-cli": (
        "claude-code.txt",
        [["claude", "--version"], ["claude", "--help"], ["claude", "auth", "status", "--help"]],
        set(),
    ),
    "codex-cli": (
        "codex.txt",
        [["codex", "--version"], ["codex", "--help"], ["codex", "exec", "--help"]],
        set(),
    ),
    "cursor-agent-cli": (
        "cursor.txt",
        [["agent", "--version"], ["agent", "--help"]],
        set(),
    ),
    "copilot-cli": (
        "copilot.txt",
        [["copilot", "--version"], ["copilot", "--help"]],
        set(),
    ),
    "antigravity-cli": (
        "antigravity.txt",
        [["agy", "--version"], ["agy", "--help"]],
        {"--yolo"},
    ),
    "pi-agent-cli": (
        "pi.txt",
        [["pi", "--version"], ["pi", "--help"], ["pi", "auth", "--help"]],
        set(),
    ),
}

FLAG_RE = re.compile(r"--[A-Za-z][A-Za-z0-9-]*")
LINK_RE = re.compile(r"\[[^\]]*\]\(([^)]+)\)")


def parse_ledger(text):
    rows = {}
    for line in text.splitlines():
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) != 6 or cells[0] in ("Skill", ":----", "---"):
            continue
        skill, _binary, _version, _against, checked, _status = cells
        rows[skill] = checked
    return rows


def frontmatter_name(path):
    text = path.read_text(encoding="utf-8")
    if not text.startswith("---\n"):
        return None, ""
    _front, sep, rest = text[4:].partition("\n---")
    if not sep:
        return None, ""
    name_m = re.search(r"^name:\s*(.+)$", _front, re.M)
    desc_m = re.search(r"^description:\s*(.+)$", _front, re.M)
    return (name_m.group(1).strip() if name_m else None), (desc_m.group(1).strip() if desc_m else "")


def update_help(today):
    HELP_DIR.mkdir(parents=True, exist_ok=True)
    failures = []
    for skill, (fname, commands, _allow) in SNAPSHOTS.items():
        parts = [f"# Captured: {today.isoformat()}", f"# Skill: {skill}", ""]
        for argv in commands:
            parts.append(f"# Command: {' '.join(argv)}")
            try:
                # argv comes only from the hardcoded SNAPSHOTS table, never user input
                proc = subprocess.run(  # nosec B603
                    argv, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL
                )
            except (FileNotFoundError, subprocess.TimeoutExpired) as exc:
                failures.append(f"{skill}: cannot run {' '.join(argv)}: {exc}")
                parts = None
                break
            if proc.returncode != 0:
                detail = (proc.stderr or proc.stdout).strip().splitlines()
                failures.append(
                    f"{skill}: {' '.join(argv)} exited {proc.returncode}"
                    + (f": {detail[0]}" if detail else "")
                )
                parts = None
                break
            parts.append(proc.stdout + proc.stderr)
            parts.append("")
        if parts is not None:
            (HELP_DIR / fname).write_text("\n".join(parts), encoding="utf-8")
            print(f"updated {HELP_DIR / fname}")
    if failures:
        for failure in failures:
            print(f"error: {failure}; keeping old snapshot", file=sys.stderr)
        raise SystemExit(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--strict", action="store_true", help="fail on stale verification dates")
    parser.add_argument("--warn-days", type=int, default=90, help="stale threshold in days (default 90)")
    parser.add_argument("--update-help", action="store_true", help="refresh help snapshots, then check")
    args = parser.parse_args()

    today = date.today()
    if args.update_help:
        update_help(today)

    errors = []
    warnings = []

    skill_dirs = sorted(p for p in SKILLS_DIR.iterdir() if p.is_dir() and (p / "SKILL.md").is_file())
    skill_names = [p.name for p in skill_dirs]
    if not skill_names:
        errors.append("no skills found under skills/")

    # Ledger rows, dates, freshness, snapshot coherence.
    ledger = parse_ledger(LEDGER.read_text(encoding="utf-8")) if LEDGER.is_file() else {}
    if not LEDGER.is_file():
        errors.append(f"ledger missing: {LEDGER.relative_to(ROOT)}")
    for name in skill_names:
        checked_raw = ledger.get(name)
        if checked_raw is None:
            errors.append(f"{name}: no row in {LEDGER.relative_to(ROOT)}")
            continue
        try:
            checked = date.fromisoformat(checked_raw)
        except ValueError:
            errors.append(f"{name}: invalid Checked date {checked_raw!r} in ledger")
            continue
        age = (today - checked).days
        if age < 0:
            errors.append(f"{name}: Checked date {checked_raw} is in the future")
        elif age > args.warn_days:
            msg = f"{name}: last verified {age} days ago (> {args.warn_days})"
            (errors if args.strict else warnings).append(msg)
        snap = SNAPSHOTS.get(name)
        if snap:
            snap_path = HELP_DIR / snap[0]
            if not snap_path.is_file():
                errors.append(f"{name}: help snapshot missing: {snap_path.relative_to(ROOT)}")
            else:
                m = re.search(r"^# Captured:\s*(\d{4}-\d{2}-\d{2})", snap_path.read_text(encoding="utf-8"), re.M)
                if m and m.group(1) != checked_raw:
                    errors.append(
                        f"{name}: snapshot captured {m.group(1)} != ledger Checked {checked_raw}; "
                        "rerun with --update-help or fix the ledger"
                    )

    # Per-skill structure, links, cited flags.
    for skill_dir in skill_dirs:
        name = skill_dir.name
        skill_md = skill_dir / "SKILL.md"
        fm_name, fm_desc = frontmatter_name(skill_md)
        if fm_name != name:
            errors.append(f"{name}: frontmatter name {fm_name!r} != directory {name!r}")
        if not fm_desc:
            errors.append(f"{name}: frontmatter description missing")
        lines = skill_md.read_text(encoding="utf-8").count("\n") + 1
        if lines > 500:
            errors.append(f"{name}: SKILL.md has {lines} lines (> 500)")

        md_files = sorted(skill_dir.rglob("*.md"))
        for md in md_files:
            text = md.read_text(encoding="utf-8")
            for target in LINK_RE.findall(text):
                target = target.split("#")[0].strip()
                if not target or target.startswith(("http://", "https://", "mailto:")):
                    continue
                if not (md.parent / target).resolve().is_file():
                    errors.append(f"{md.relative_to(ROOT)}: broken relative link {target!r}")

        snap = SNAPSHOTS.get(name)
        if snap:
            snap_path = HELP_DIR / snap[0]
            if snap_path.is_file():
                help_text = snap_path.read_text(encoding="utf-8")
                cited = set()
                for md in md_files:
                    cited |= set(FLAG_RE.findall(md.read_text(encoding="utf-8")))
                cited -= snap[2]  # allowlisted negative citations
                for flag in sorted(cited):
                    if flag not in help_text:
                        errors.append(f"{name}: cited flag {flag} not in {snap_path.name}")

    # README skills list agrees with skills/ directories.
    readme = README.read_text(encoding="utf-8")
    m = re.search(r"<!-- START-SKILLS -->(.*?)<!-- END-SKILLS -->", readme, re.S)
    readme_skills = re.findall(r"\*\*\[([^\]]+)\]\(skills/", m.group(1)) if m else []
    if sorted(readme_skills) != sorted(skill_names):
        errors.append(f"README skills list {sorted(readme_skills)} != skills/ directories {sorted(skill_names)}")

    # Plugin manifests agree with each other.
    manifests = []
    for manifest in MANIFESTS:
        try:
            manifests.append(json.loads(manifest.read_text(encoding="utf-8")))
        except (FileNotFoundError, json.JSONDecodeError) as exc:
            errors.append(f"{manifest.relative_to(ROOT)}: unreadable: {exc}")
    if len(manifests) == 2:
        if manifests[0].get("version") != manifests[1].get("version"):
            errors.append(
                f"plugin versions differ: {manifests[0].get('version')} vs {manifests[1].get('version')}"
            )
        if set(manifests[0].get("keywords", [])) != set(manifests[1].get("keywords", [])):
            errors.append("plugin keyword sets differ between manifests")

    for warning in warnings:
        print(f"warning: {warning}", file=sys.stderr)
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    if errors:
        print(f"check_skills: {len(errors)} error(s)", file=sys.stderr)
        return 1
    print(f"check_skills: OK ({len(skill_names)} skills, {len(warnings)} warning(s))")
    return 0


if __name__ == "__main__":
    sys.exit(main())
