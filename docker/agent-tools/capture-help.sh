#!/usr/bin/env bash
# Runs inside the maintainer image. The repo is mounted read-only at /work (WORKDIR);
# only docs/research/help is writable.
set -Eeuo pipefail

mkdir -p "$HOME"

# Fail before writing anything if a binary is missing.
for tool in claude codex agent copilot agy pi fx dsh; do
	command -v "$tool" >/dev/null
done

# The six binaries covered by check_skills.py. Writes docs/research/help/*.txt.
python3 scripts/check_skills.py --update-help

# fx and dsh: snapshot only, kept to catch up on CLI options. Nothing enforces them yet.
# Write to a temp file first so a failing --help cannot leave a partial snapshot.
for tool in fx dsh; do
	tmp="$(mktemp)"
	{
		echo "# Tool: $tool (snapshot only; not enforced by check_skills.py)"
		echo
		"$tool" --version
		echo
		"$tool" --help
	} >"$tmp"
	cp "$tmp" "docs/research/help/$tool.txt"
	rm -f "$tmp"
done
