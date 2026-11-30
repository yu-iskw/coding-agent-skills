# shellcheck shell=bash
# Claude Code native provider tests (AC-01..AC-06, AC-14, AC-18).
# shellcheck disable=SC2016

test_claude_native_suite() {
	local base
	base="$(make_test_dir)"
	local repo="${base}/repo"
	local wt="${base}/wt-feature"
	local bin_dir="${base}/bin"
	local plain_marker="${base}/plain-agents-invoked"

	git_init_clean "${repo}"
	git -C "${repo}" worktree add -q -b feature/status "${wt}"

	local test_path
	test_path="$(clean_test_path "${bin_dir}")"

	# AC-01: Trusted Claude CLI absent -> not_installed
	local out="" rc=0
	set +e
	out="$(PATH="/usr/bin:/bin" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "1" "AC-01 absent claude exits 1"
	assert_jq "${out}" '(.providers[] | select(.id=="claude-native") | .status) == "not_installed"' "AC-01 status is not_installed"

	# AC-02: Unsupported version (missing --json or missing --cwd), never launches plain `claude agents`
	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 0.9.0' ;;
  agents)
    if [[ \"\${2:-}\" == '--help' ]]; then
      echo 'Usage: claude agents (interactive only)'
      exit 0
    fi
    touch '${plain_marker}'
    exit 1
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "1" "AC-02 unsupported claude exits 1"
	assert_jq "${out}" '(.providers[] | select(.id=="claude-native") | .status) == "unsupported"' "AC-02 status is unsupported"
	if [[ -e ${plain_marker} ]]; then
		fail_test "AC-02 never runs plain claude agents" "plain agents invoked"
	else
		pass_test "AC-02 never runs plain claude agents"
	fi

	# AC-03 & AC-14: Valid empty [] vs provider execution error
	make_fake_bin "${bin_dir}" "claude" '
case "$1" in
  --version) echo "claude 2.1.0" ;;
  agents)
    if [[ "$2" == "--help" ]]; then echo "claude agents --json --all --cwd PATH"; exit 0; fi
    echo "[]"
    ;;
esac
'
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-03 valid empty exits 0"
	assert_jq "${out}" '.coverage == "partial" and (.sessions | length) == 0' "AC-03 valid empty has sessions=[] and partial coverage"

	make_fake_bin "${bin_dir}" "claude" '
case "$1" in
  --version) echo "claude 2.1.0" ;;
  agents)
    if [[ "$2" == "--help" ]]; then echo "claude agents --json --all --cwd PATH"; exit 0; fi
    echo "auth failure secret" >&2
    exit 1
    ;;
esac
'
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "1" "AC-14 provider error exits 1"
	assert_jq "${out}" '(.providers[] | select(.id=="claude-native") | .status) == "error"' "AC-14 provider status is error"

	# AC-04: Active, waiting, approval, input, blocked, idle mappings
	local fix1="${base}/fix1.json"
	sed -e "s|__REPO_ROOT__|${repo}|g" -e "s|__WORKTREE__|${wt}|g" \
		"${FIXTURES_DIR}/claude-native/states_active_and_waiting.json" >"${fix1}"

	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --all --cwd PATH'; exit 0; fi
    cwd_arg=''
    while [[ \$# -gt 0 ]]; do
      if [[ \"\$1\" == '--cwd' ]]; then cwd_arg=\"\$2\"; shift 2; else shift; fi
    done
    jq -c --arg c \"\$cwd_arg\" '[.[] | select(.cwd == \$c)]' '${fix1}'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-04 exits 0"
	validate_envelope_schema "${out}" "AC-04 schema valid"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-work-1") | (.session_status=="running" and .process_status=="alive" and .execution.outcome=="in_progress" and .last_activity_at==null and .started_at != null))' "AC-04 working/busy normalized"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-perm-2") | (.session_status=="waiting_for_approval" and .waiting_reason=="permission_prompt" and .workspace.relationship=="linked_worktree"))' "AC-04 permission_prompt on linked worktree"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-sbox-3") | (.session_status=="waiting_for_approval" and .waiting_reason=="sandbox_request"))' "AC-04 sandbox_request"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-input-4") | (.session_status=="waiting_for_input" and .waiting_reason=="input_needed"))' "AC-04 input_needed"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-worker-5") | (.session_status=="blocked" and .waiting_reason=="worker_request"))' "AC-04 worker_request"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-dialog-6") | (.session_status=="blocked" and .waiting_reason=="dialog_open"))' "AC-04 dialog_open"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-idle-7") | (.session_status=="idle" and .execution.outcome=="unknown"))' "AC-04 idle does not imply outcome"

	# AC-05: Retained terminal runs (--include-finished)
	local fix2="${base}/fix2.json"
	sed -e "s|__REPO_ROOT__|${repo}|g" \
		"${FIXTURES_DIR}/claude-native/retained_terminal.json" >"${fix2}"
	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --all --cwd PATH'; exit 0; fi
    if [[ \"\$*\" == *'--all'* ]]; then
      cat '${fix2}'
    else
      echo '[]'
    fi
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --include-finished --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-05 exits 0"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-done-alive") | (.session_status=="idle" and .process_status=="alive" and .execution.outcome=="succeeded" and .task.status=="unknown" and .deliverable_status=="unknown"))' "AC-05 done+alive"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-done-nolive") | (.session_status=="unknown" and .process_status=="unknown" and .execution.outcome=="succeeded"))' "AC-05 done+null pid"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-failed") | (.session_status=="error" and .execution.outcome=="failed"))' "AC-05 failed"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-stopped") | (.session_status=="stopped" and .process_status=="exited" and .execution.outcome=="unknown"))' "AC-05 stopped never implies success"

	# AC-06 & AC-18: Unknown enum, contradiction, malformed row, and sensitive field stripping
	local fix3="${base}/fix3.json"
	sed -e "s|__REPO_ROOT__|${repo}|g" \
		"${FIXTURES_DIR}/claude-native/edge_and_untrusted.json" >"${fix3}"
	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --all --cwd PATH'; exit 0; fi
    cat '${fix3}'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-06/AC-18 exits 0"
	validate_envelope_schema "${out}" "AC-06 schema valid"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-unknown-1") | (.session_status=="unknown" and any(.diagnostics[]; .code=="unknown_native_state")))' "AC-06 unknown enum produces unknown_native_state"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sess-conflict-2") | (.session_status=="unknown" and any(.diagnostics[]; .code=="conflicting_evidence")))' "AC-06 contradiction produces conflicting_evidence"
	assert_jq "${out}" '(.sessions[] | select(.id==null) | .selectable == false)' "AC-06 missing ID retained as unselectable in authorized repo"
	assert_not_contains "${out}" "SECRET_TITLE_SHOULD_NOT_APPEAR" "AC-18 title stripped"
	assert_not_contains "${out}" "sk-secret-token-12345" "AC-18 token stripped"
	assert_not_contains "${out}" "secret.jsonl" "AC-18 transcriptPath stripped"
	assert_not_contains "${out}" "supersecret" "AC-18 commandLine stripped"

	# ANSI-only sessionId and whitespace-only state must still pass schema (no empty minLength violations)
	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --cwd PATH'; exit 0; fi
    printf '[{\"id\":\"   \",\"sessionId\":\"\\\\u001b[31m\\\\u001b[0m\",\"cwd\":\"%s\",\"state\":\"   \"}]\n' '${repo}'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "ANSI-only ID / whitespace state exits 0"
	validate_envelope_schema "${out}" "ANSI-only ID / whitespace state passes schema"

	# state="stopped" with live pid=123 must map process_status to "unknown" (never "alive")
	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --cwd PATH'; exit 0; fi
    printf '[{\"id\":\"s-st\",\"sessionId\":\"sid-st-pid\",\"cwd\":\"%s\",\"state\":\"stopped\",\"pid\":123}]\n' '${repo}'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "stopped+pid exits 0"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sid-st-pid") | (.session_status=="stopped" and .process_status=="unknown" and .execution.outcome=="unknown"))' "state=stopped with live pid maps process_status to unknown"
}

test_claude_native_suite
