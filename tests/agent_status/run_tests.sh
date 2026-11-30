#!/usr/bin/env bash
# Offline shell test runner for skills/agent-status (AC-01..AC-26).

set -Eeuo pipefail

SCRIPT_DIR="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=helpers.sh
source "${SCRIPT_DIR}/helpers.sh"

trap cleanup_test_tmps EXIT

main() {
	local suite
	for suite in \
		"${SCRIPT_DIR}/test_scope.sh" \
		"${SCRIPT_DIR}/test_runner.sh" \
		"${SCRIPT_DIR}/test_claude_native.sh" \
		"${SCRIPT_DIR}/test_p1_p2_providers.sh" \
		"${SCRIPT_DIR}/test_merge.sh" \
		"${SCRIPT_DIR}/test_cli_e2e.sh"; do
		printf 'Running %s...\n' "$(basename -- "${suite}")"
		# shellcheck disable=SC1090
		source "${suite}"
	done

	printf '\nSummary: %d passed, %d failed\n' "${TEST_PASS}" "${TEST_FAIL}"
	if [[ ${TEST_FAIL} -gt 0 ]]; then
		return 1
	fi
	return 0
}

main "$@"
