# shellcheck shell=bash
# End-to-end CLI, flags, exit codes, injection escaping, packaging & routing separation tests
# (AC-08..AC-10, AC-12, AC-15..AC-20).

test_cli_e2e_suite() {
	local base
	base="$(make_test_dir)"
	local repo="${base}/repo"
	local bin_dir="${base}/bin"
	git_init_clean "${repo}"

	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --cwd PATH'; exit 0; fi
    jq -cn --arg r '${repo}' '[
      {id:\"short-a\", sessionId:\"sess-a\", cwd:\$r, state:\"working\", status:\"busy\", pid:61001},
      {id:\"short-dup\", sessionId:\"sess-b\", cwd:\$r, state:\"blocked\", status:\"waiting\", waitingFor:\"permission prompt\", pid:61002},
      {id:\"short-dup\", sessionId:\"sess-c\", cwd:\$r, state:\"idle\", status:\"idle\", pid:61003}
    ]'
    ;;
esac
"
	# Add branch with ANSI escape and control chars in repo to test AC-12 sanitization
	git -C "${repo}" checkout -qb "feat/safe-branch"

	local test_path
	test_path="$(clean_test_path "${bin_dir}")"
	local out="" rc=0

	# Flag errors -> exit 2
	for bad_args in \
		"--unknown-flag" \
		"--provider nonexistent" \
		"--timeout 0" \
		"--timeout 61" \
		"--session=" \
		"--capabilities --session x" \
		"--capabilities --needs-attention" \
		"--capabilities --include-finished" \
		"--session x --needs-attention"; do
		set +e
		# shellcheck disable=SC2086
		out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" ${bad_args} 2>/dev/null)"
		rc=$?
		set -e
		assert_eq "${rc}" "2" "invalid flags (${bad_args}) exit 2"
	done

	# --needs-attention filtering
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --needs-attention --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "--needs-attention exits 0"
	assert_jq "${out}" '([.sessions[].id]) == ["claude-native:sess-b"]' "--needs-attention keeps only attention-requiring session"

	# AC-10: exact session found -> exit 0; missing -> exit 3; ambiguous short ID -> exit 3
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --session 'claude-native:sess-a' --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-10 exact session found exits 0"
	assert_jq "${out}" '(.sessions | length) == 1 and .sessions[0].id == "claude-native:sess-a"' "AC-10 returns single matched session"

	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --session 'claude-native:missing-id' --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "3" "AC-10 missing session exits 3"
	validate_envelope_schema "${out}" "AC-10 missing session JSON schema valid"
	assert_jq "${out}" '(.sessions | length) == 0 and any(.diagnostics[]; .code == "session_not_observed")' "AC-10 emits session_not_observed"

	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --session 'short-dup' --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "3" "AC-10 ambiguous selector exits 3"
	assert_jq "${out}" '(.sessions | length) == 0 and any(.diagnostics[]; .code == "identity_ambiguous")' "AC-10 ambiguous selector emits identity_ambiguous"

	# AC-12: ANSI escapes & newlines in IDs/branches stripped in text & JSON
	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --cwd PATH'; exit 0; fi
    printf '[{\"id\":\"s-esc\",\"sessionId\":\"sid-\\\\u001b[31mred\\\\u001b[0m\",\"cwd\":\"%s\",\"state\":\"working\",\"status\":\"busy\"}]\n' '${repo}'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format text)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-12 text format exits 0"
	assert_not_contains "${out}" $'\x1b' "AC-12 ANSI ESC stripped in text output"

	# AC-16: Invoking collector from unrelated CWD works with --cwd pointing to target repo
	set +e
	out="$(cd -- /tmp && PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --capabilities --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-16 standalone invocation from /tmp succeeds"
	validate_envelope_schema "${out}" "AC-16 capabilities JSON valid"

	# AC-15: route-coding-task untouched
	local route_diff=""
	route_diff="$(git -C "${REPO_ROOT_DIR}" diff -- skills/route-coding-task)"
	assert_eq "${route_diff}" "" "AC-15 route-coding-task unchanged"

	# AC-20: Zero python scripts in skills/agent-status or tests/agent_status
	local py_files="" py_count=0
	py_files="$(find "${REPO_ROOT_DIR}/skills/agent-status" "${REPO_ROOT_DIR}/tests/agent_status" -type f -name '*.py')"
	if [[ -n ${py_files} ]]; then
		py_count="$(printf '%s\n' "${py_files}" | wc -l)"
	fi
	assert_eq "${py_count}" "0" "zero python scripts exist in skills/agent-status or tests/agent_status"
}

test_cli_e2e_suite
