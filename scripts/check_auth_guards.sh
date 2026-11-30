#!/usr/bin/env bash
# Enforce the Antigravity account gate in skills/. Exits 1 if the gate is missing or a
# skill recommends --dangerously-skip-permissions outside a "never"/"do not" sentence.

set -Eeuo pipefail

SCRIPT_DIR="$(dirname "$0")"
ROOT_DIR="$(dirname "${SCRIPT_DIR}")"
SKILLS_DIR="${ROOT_DIR}/skills"
ANTIGRAVITY_SKILL="${SKILLS_DIR}/antigravity-cli/SKILL.md"

failed=0

if [[ ! -f ${ANTIGRAVITY_SKILL} ]]; then
	echo "Missing ${ANTIGRAVITY_SKILL}"
	exit 1
fi

for required in modelProvider GEMINI_API_KEY; do
	if ! grep -qF -- "${required}" "${ANTIGRAVITY_SKILL}"; then
		echo "${ANTIGRAVITY_SKILL} must mention ${required} (Account and terms gate)"
		failed=1
	fi
done

unsafe_flag_lines="$(grep -rnF -e '--dangerously-skip-permissions' "${SKILLS_DIR}" | grep -viE 'never|do not' || true)"
if [[ -n ${unsafe_flag_lines} ]]; then
	echo "--dangerously-skip-permissions must appear only in a never/do not sentence:"
	echo "${unsafe_flag_lines}"
	failed=1
fi

if [[ ${failed} -eq 0 ]]; then
	echo "Auth guards passed."
fi
exit "${failed}"
