# shellcheck shell=bash
# Merge, precedence, conflict detection, and deterministic ordering tests (AC-13, AC-23, AC-24, AC-25).

test_merge_suite() {
	local base
	base="$(make_test_dir)"
	local repo="${base}/repo"
	local bin_dir="${base}/bin"
	git_init_clean "${repo}"

	local now_ts
	now_ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
	local test_path
	test_path="$(clean_test_path "${bin_dir}")"

	# AC-23 & AC-24:
	# - Session shared-1: claude-native (running, current, high) + orca (running, task-42) + agent-deck (stale idle)
	#   -> merges into ONE session with session_status=running (fresh beats stale) and task-42
	# - Unproven overlap on same repo/agent without shared sessionId: claude short_id bg-only + orca term-only
	#   -> kept separate with identity_ambiguous diagnostic
	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --cwd PATH'; exit 0; fi
    jq -cn --arg r '${repo}' '[
      {id:\"bg-1\", sessionId:\"sess-shared-1\", cwd:\$r, state:\"working\", status:\"busy\", pid:51001},
      {id:\"bg-only\", cwd:\$r, state:\"working\", status:\"busy\", pid:51002}
    ]'
    ;;
esac
"
	make_fake_bin "${bin_dir}" "orca" "
case \"\$1\" in
  --version) echo 'orca 1.4.2' ;;
  status)
    if [[ \"\${2:-}\" == '--help' ]]; then echo 'orca status --host local --json'; exit 0; fi
    echo '{\"running\":true,\"hostScope\":\"local\",\"runtimeId\":\"rt-1\",\"omittedHosts\":[]}'
    ;;
  terminal)
    if [[ \"\${3:-}\" == '--help' ]]; then echo 'orca terminal list --host local --worktree PATH --json'; exit 0; fi
    jq -cn --arg r '${repo}' '[
      {terminalId:\"term-shared\", agent:\"claude-code\", cwd:\$r, status:\"running\", nativeSessionId:\"sess-shared-1\", taskId:\"task-42\", taskStatus:\"in_progress\"},
      {terminalId:\"term-only\", agent:\"claude-code\", cwd:\$r, status:\"idle\"}
    ]'
    ;;
esac
"
	make_fake_bin "${bin_dir}" "agent-deck" "
case \"\$1\" in
  --version) echo 'agent-deck 0.8.0' ;;
  list)
    if [[ \"\${2:-}\" == '--help' ]]; then echo 'agent-deck list --json --no-archived --cwd PATH'; exit 0; fi
    jq -cn --arg r '${repo}' '{sessions:[
      {id:\"deck-shared\", nativeSessionId:\"sess-shared-1\", agent:\"claude\", cwd:\$r, status:\"idle\", statusSource:\"cached\", observedAt:\"2020-01-01T00:00:00Z\"}
    ]}'
    ;;
esac
"

	local out1="" out2="" rc=0
	set +e
	out1="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --provider orca --provider agent-deck --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-23/24 merge run exits 0"
	validate_envelope_schema "${out1}" "AC-23/24 merged envelope valid"
	assert_jq "${out1}" '(.sessions[] | select(.id=="claude-native:sess-shared-1") | (.session_status=="running" and .task.id=="task-42" and .execution_host.id=="orca:rt-1" and (.identities | length)==4 and any(.diagnostics[]; .code=="stale_observation") and (any(.diagnostics[]; .code=="identity_ambiguous") | not)))' "AC-23/24 merges verified session_id cleanly without false-positive identity_ambiguous"
	assert_jq "${out1}" '(.sessions[] | select(.id=="claude-native:bg-only") | any(.diagnostics[]; .code=="identity_ambiguous"))' "AC-23 unproven overlap keeps separate row with identity_ambiguous"
	assert_jq "${out1}" '(.sessions[] | select(.id=="orca:term-only") | any(.diagnostics[]; .code=="identity_ambiguous"))' "AC-23 unproven manager row flagged identity_ambiguous"

	# AC-13: Repeated identical observations preserve deterministic ordering and normalized fields
	set +e
	out2="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --provider orca --provider agent-deck --scope repo --cwd "${repo}" --format json)"
	set -e
	local norm1 norm2
	norm1="$(jq -c '[.sessions[] | {id, agent, session_status, process_status, execution, task}]' <<<"${out1}")"
	norm2="$(jq -c '[.sessions[] | {id, agent, session_status, process_status, execution, task}]' <<<"${out2}")"
	assert_eq "${norm1}" "${norm2}" "AC-13 deterministic ordering and normalized values across runs"

	# AC-25: Two contradictory current authoritative (high-confidence) observations -> unknown + conflicting_evidence
	make_fake_bin "${bin_dir}" "agent-deck" "
case \"\$1\" in
  --version) echo 'agent-deck 0.8.0' ;;
  list)
    if [[ \"\${2:-}\" == '--help' ]]; then echo 'agent-deck list --json --no-archived --cwd PATH'; exit 0; fi
    jq -cn --arg r '${repo}' --arg ts '${now_ts}' '{sessions:[
      {id:\"deck-conflict\", nativeSessionId:\"sess-shared-1\", agent:\"claude\", cwd:\$r, status:\"idle\", statusSource:\"hook\", observedAt:\$ts}
    ]}'
    ;;
esac
"
	local out3=""
	set +e
	out3="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --provider agent-deck --scope repo --cwd "${repo}" --format json)"
	set -e
	assert_jq "${out3}" '(.sessions[] | select(.id=="claude-native:sess-shared-1") | (.session_status=="unknown" and any(.diagnostics[]; .code=="conflicting_evidence")))' "AC-25 contradictory current authoritative claims resolve to unknown + conflicting_evidence"

	# Unselectable (id: null) cross-provider rows on same repo/agent must trigger identity_ambiguous
	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --cwd PATH'; exit 0; fi
    jq -cn --arg r '${repo}' '[{cwd:\$r, state:\"working\", status:\"busy\"}]'
    ;;
esac
"
	make_fake_bin "${bin_dir}" "orca" "
case \"\$1\" in
  --version) echo 'orca 1.4.2' ;;
  status)
    if [[ \"\${2:-}\" == '--help' ]]; then echo 'orca status --host local --json'; exit 0; fi
    echo '{\"running\":true,\"hostScope\":\"local\",\"runtimeId\":\"rt-1\",\"omittedHosts\":[]}'
    ;;
  terminal)
    if [[ \"\${3:-}\" == '--help' ]]; then echo 'orca terminal list --host local --worktree PATH --json'; exit 0; fi
    jq -cn --arg r '${repo}' '[{terminalId:\"term-only-2\", agent:\"claude-code\", cwd:\$r, status:\"running\"}]'
    ;;
esac
"
	local out4=""
	set +e
	out4="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --provider orca --scope repo --cwd "${repo}" --format json)"
	set -e
	assert_jq "${out4}" '(.sessions[] | select(.id==null) | any(.diagnostics[]; .code=="identity_ambiguous"))' "unselectable row gets identity_ambiguous when another provider sees same repo/agent"
	assert_jq "${out4}" '(.sessions[] | select(.id=="orca:term-only-2") | any(.diagnostics[]; .code=="identity_ambiguous"))' "named row gets identity_ambiguous when unselectable peer sees same repo/agent"
}

test_merge_suite
