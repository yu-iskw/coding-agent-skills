#!/usr/bin/env bash
# Enforce the Antigravity account and terms gate in skills/. Exits 1 if a required rule is missing,
# the superseded consumer-login prohibition returns, or a skill recommends --dangerously-skip-permissions
# outside a "never"/"do not" sentence.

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

require_phrase() {
	if ! grep -qF -- "$1" "${ANTIGRAVITY_SKILL}"; then
		echo "${ANTIGRAVITY_SKILL} must contain: $1"
		failed=1
	fi
}

forbid_phrase() {
	if grep -qF -- "$1" "${ANTIGRAVITY_SKILL}"; then
		echo "${ANTIGRAVITY_SKILL} must not contain: $1"
		failed=1
	fi
}

# Attended runs are allowed on a personal login; unattended or high-volume runs need API key, ADC, or Enterprise.
require_phrase "### Attended runs"
require_phrase "### Unattended or high-volume runs"
require_phrase "modelProvider"
require_phrase "GEMINI_API_KEY"
require_phrase "AGY_ADC_AUTH=true"
require_phrase "Enterprise"
# A dated Terms check must be present; the exact date moves on each re-verification.
grep -qE 'checked [0-9]{4}-[0-9]{2}-[0-9]{2}' "${ANTIGRAVITY_SKILL}" || {
	echo "${ANTIGRAVITY_SKILL} must contain a dated Terms check (checked YYYY-MM-DD)"
	failed=1
}

# The three Never rules and the unattended prohibition.
require_phrase "**Never** reuse, copy, or extract Antigravity OAuth tokens"
require_phrase "**Never** modify, patch, or wrap"
require_phrase "**Never** pool, share, or rotate Antigravity accounts"
require_phrase "unattended (loops, cron jobs, queues, or CI) on a personal Google login"

# Recommended headless flags.
require_phrase "--sandbox"
require_phrase "--print-timeout 15m"

# The superseded consumer-login prohibition must not return.
forbid_phrase "consumer Google"
forbid_phrase "consumer login"
forbid_phrase "prohibited"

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
