# shellcheck shell=bash
# P1/P2 provider tests: Orca, Agent Deck, Codex App Server (AC-21, AC-22, AC-26).
# shellcheck disable=SC2016

test_p1_p2_providers_suite() {
	local base
	base="$(make_test_dir)"
	local repo="${base}/repo"
	local bin_dir="${base}/bin"
	git_init_clean "${repo}"

	local now_ts
	now_ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
	local test_path
	test_path="$(clean_test_path "${bin_dir}")"

	# 1. Orca: local runtime + omitted hosts + plain shell terminal exclusion + task tracking (AC-22)
	local orca_fix="${base}/orca.json"
	sed -e "s|__REPO_ROOT__|${repo}|g" "${FIXTURES_DIR}/orca/local_and_omitted.json" >"${orca_fix}"

	make_fake_bin "${bin_dir}" "orca" "
case \"\$1\" in
  --version) echo 'orca 1.4.2' ;;
  status)
    if [[ \"\${2:-}\" == '--help' ]]; then echo 'orca status --host local --json'; exit 0; fi
    jq -c '{running, hostScope, runtimeId, omittedHosts}' '${orca_fix}'
    ;;
  terminal)
    if [[ \"\${3:-}\" == '--help' ]]; then echo 'orca terminal list --host local --worktree PATH --json'; exit 0; fi
    jq -c '.terminals' '${orca_fix}'
    ;;
esac
"
	local out="" rc=0
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider orca --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-22 Orca exits 0"
	validate_envelope_schema "${out}" "AC-22 Orca envelope valid"
	assert_jq "${out}" '(.providers[] | select(.id=="orca") | (.status=="partial" and any(.diagnostics[]; .code=="unverified_host_scope")))' "AC-22 omitted remote hosts flagged"
	assert_jq "${out}" '(.sessions | length) == 1 and .sessions[0].id == "orca:term-agent-1" and .sessions[0].task.id == "task-42" and .sessions[0].task.status == "in_progress" and .sessions[0].deliverable_status == "unknown"' "AC-22 excludes shell and remote terminals and preserves task separately"

	# Orca with hostScope="remote" must be rejected even if --host is advertised in terminal list --help
	make_fake_bin "${bin_dir}" "orca" '
case "$1" in
  --version) echo "orca 1.4.2" ;;
  status)
    if [[ "${2:-}" == "--help" ]]; then echo "orca status --json"; exit 0; fi
    echo "{\"running\":true,\"hostScope\":\"remote\",\"runtimeId\":\"rt-1\"}"
    ;;
  terminal)
    if [[ "${3:-}" == "--help" ]]; then echo "orca terminal list --host local --worktree PATH --json"; exit 0; fi
    echo "[]"
    ;;
esac
'
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider orca --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "1" "Orca remote hostScope rejected even when terminal list advertises --host"
	assert_jq "${out}" '(.providers[] | select(.id=="orca") | .status) == "not_authorized"' "Orca remote hostScope produces not_authorized"

	# Orca all-local enriches missing taskStatus from orchestration task-list
	make_fake_bin "${bin_dir}" "orca" "
case \"\$1\" in
  --version) echo 'orca 1.4.2' ;;
  status)
    if [[ \"\${2:-}\" == '--help' ]]; then echo 'orca status --host local --json'; exit 0; fi
    echo '{\"running\":true,\"hostScope\":\"local\",\"runtimeId\":\"rt-1\",\"omittedHosts\":[]}'
    ;;
  terminal)
    if [[ \"\${3:-}\" == '--help' ]]; then echo 'orca terminal list --host local --worktree PATH --json'; exit 0; fi
    jq -cn --arg r '${repo}' '[{terminalId:\"term-task\", agent:\"claude-code\", cwd:\$r, status:\"idle\", taskId:\"task-99\"}]'
    ;;
  orchestration)
    if [[ \"\${3:-}\" == '--help' ]]; then echo 'orca orchestration task-list --host local --json'; exit 0; fi
    echo '{\"tasks\":[{\"id\":\"task-99\",\"status\":\"succeeded\"}]}'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider orca --scope all-local --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "Orca all-local task-list enrichment exits 0"
	assert_jq "${out}" '(.sessions[] | select(.id=="orca:term-task") | (.task.id=="task-99" and .task.status=="succeeded"))' "Orca all-local enriches task status from orchestration task-list"

	# AC-21: Orca stopped -> claude-native still works
	make_fake_bin "${bin_dir}" "orca" '
case "$1" in
  --version) echo "orca 1.4.2" ;;
  status) echo "{\"running\":false}" ;;
  terminal) echo "orca terminal list --host local --worktree PATH --json" ;;
esac
'
	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --cwd PATH'; exit 0; fi
    echo '[{\"id\":\"c1\",\"sessionId\":\"sid-1\",\"cwd\":\"${repo}\",\"state\":\"working\",\"status\":\"busy\"}]'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --provider orca --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-21 claude-native succeeds when Orca stopped"
	assert_jq "${out}" '(.providers[] | select(.id=="orca") | .status) == "unavailable"' "AC-21 Orca reports unavailable"
	assert_jq "${out}" '(.sessions | length) == 1 and .sessions[0].id == "claude-native:sid-1"' "AC-21 native session preserved"

	# 2. Agent Deck: repo scope rejected without filter; all-local works, stale >30s flagged, pane fields stripped
	local deck_fix="${base}/deck.json"
	sed -e "s|__REPO_ROOT__|${repo}|g" -e "s|__FRESH_TS__|${now_ts}|g" "${FIXTURES_DIR}/agent-deck/live_and_stale.json" >"${deck_fix}"

	make_fake_bin "${bin_dir}" "agent-deck" "
case \"\$1\" in
  --version) echo 'agent-deck 0.8.0' ;;
  list)
    if [[ \"\${2:-}\" == '--help' ]]; then echo 'agent-deck list --json --no-archived --cached --report-format'; exit 0; fi
    cat '${deck_fix}'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider agent-deck --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "1" "Agent Deck refuses repo scope without verified filter"
	assert_jq "${out}" '(.providers[] | select(.id=="agent-deck") | .status) == "not_authorized"' "Agent Deck status not_authorized in repo scope"

	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider agent-deck --scope all-local --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "Agent Deck all-local exits 0"
	validate_envelope_schema "${out}" "Agent Deck envelope valid"
	assert_jq "${out}" '(.sessions | length) == 3' "Agent Deck excludes archived row"
	assert_jq "${out}" '(.sessions[] | select(.id=="agent-deck:deck-stale-2") | (.session_status=="idle" and .execution.outcome=="unknown" and any(.diagnostics[]; .code=="stale_observation")))' "Agent Deck stale cached idle does not imply success"
	assert_jq "${out}" '(.sessions[] | select(.id=="agent-deck:deck-wait-3") | .session_status) == "blocked"' "Agent Deck generic waiting maps to blocked"
	assert_not_contains "${out}" "SECRET_PANE_LINE" "Agent Deck strips paneContent"
	assert_not_contains "${out}" "SECRET_DECK_TITLE" "Agent Deck strips title"

	# Fractional-second and offset ISO-8601 timestamps in Agent Deck normalize and detect staleness
	make_fake_bin "${bin_dir}" "agent-deck" "
case \"\$1\" in
  --version) echo 'agent-deck 0.8.0' ;;
  list)
    if [[ \"\${2:-}\" == '--help' ]]; then echo 'agent-deck list --json --no-archived'; exit 0; fi
    jq -cn --arg r '${repo}' --arg fresh '${now_ts%Z}.456Z' '{sessions:[
      {id:\"deck-frac-fresh\", agent:\"codex\", cwd:\$r, status:\"running\", observedAt:\$fresh},
      {id:\"deck-off-stale\", agent:\"codex\", cwd:\$r, status:\"idle\", observedAt:\"2020-01-01T00:00:00.123+02:00\"}
    ]}'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider agent-deck --scope all-local --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "Agent Deck fractional/offset timestamps exit 0"
	validate_envelope_schema "${out}" "Agent Deck fractional/offset timestamps pass schema"
	assert_jq "${out}" '(.sessions[] | select(.id=="agent-deck:deck-frac-fresh") | .evidence[0].freshness) == "current"' "Fractional-second UTC timestamp treated as current"
	assert_jq "${out}" '(.sessions[] | select(.id=="agent-deck:deck-off-stale") | (.evidence[0].freshness == "stale" and any(.diagnostics[]; .code == "stale_observation")))' "Timezone-offset timestamp normalized to UTC and flagged stale"

	# AGENT_STATUS_ALLOW_PANE_DERIVED=0 disables Agent Deck
	set +e
	out="$(AGENT_STATUS_ALLOW_PANE_DERIVED=0 PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider agent-deck --scope all-local --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "1" "AGENT_STATUS_ALLOW_PANE_DERIVED=0 exits 1"
	assert_jq "${out}" '(.providers[] | select(.id=="agent-deck") | .status) == "not_authorized"' "AGENT_STATUS_ALLOW_PANE_DERIVED=0 produces not_authorized"

	# 3. Codex App Server (P2): notLoaded -> unknown (AC-26), active+waitingOnApproval, systemError
	local codex_fix="${base}/codex.json"
	sed -e "s|__REPO_ROOT__|${repo}|g" "${FIXTURES_DIR}/codex-native/threads.json" >"${codex_fix}"

	make_fake_bin "${bin_dir}" "codex" "
case \"\$1\" in
  --version) echo 'codex 0.25.0' ;;
  app-server)
    if [[ \"\${2:-}\" == '--help' ]]; then echo 'codex app-server --observe-json --include-turns=false --cwd PATH'; exit 0; fi
    cat '${codex_fix}'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider codex-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-26 Codex App Server exits 0"
	validate_envelope_schema "${out}" "AC-26 Codex envelope valid"
	assert_jq "${out}" '(.sessions[] | select(.id=="codex-native:th-not-loaded") | (.session_status=="unknown" and .process_status=="unknown" and .execution.outcome=="unknown"))' "AC-26 notLoaded maps strictly to unknown"
	assert_jq "${out}" '(.sessions[] | select(.id=="codex-native:th-active-approval") | (.session_status=="waiting_for_approval" and .waiting_reason=="permission_prompt" and .process_status=="alive"))' "AC-26 active+waitingOnApproval"
	assert_jq "${out}" '(.sessions[] | select(.id=="codex-native:th-idle") | (.session_status=="idle" and .process_status=="alive"))' "AC-26 idle+loaded"
	assert_jq "${out}" '(.sessions[] | select(.id=="codex-native:th-syserr") | (.session_status=="error" and .execution.outcome=="failed"))' "AC-26 systemError"
	assert_not_contains "${out}" "SECRET_CODEX_PREVIEW" "Codex omits preview"
}

test_p1_p2_providers_suite
