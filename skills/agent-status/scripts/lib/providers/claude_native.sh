# shellcheck shell=bash
# Claude Code native provider adapter (claude-native - P0).
# shellcheck disable=SC2034,SC2153,SC2310

readonly CLAUDE_SCOPES_JSON='["repo","workspace","all-local"]'

provider_claude_capabilities() {
	probe_provider_capabilities "claude-native" "claude" "$1" "$2" "${CLAUDE_SCOPES_JSON}" "true"
}

CLAUDE_BIN=""
CLAUDE_INC_FIN="false"
CLAUDE_SUPPORTS_ALL=1

claude_build_cmd() {
	local root="$1"
	PROV_CMD=("${CLAUDE_BIN}" "agents" "--json")
	[[ ${CLAUDE_INC_FIN} == "true" && ${CLAUDE_SUPPORTS_ALL} -eq 1 ]] && PROV_CMD+=("--all")
	[[ -n ${root} ]] && PROV_CMD+=("--cwd" "${root}")
	return 0
}

read -r -d '' CLAUDE_UNWRAP_JQ <<'EOF' || true
(
	if type == "array" then .[]
	elif (type == "object" and (.agents | type == "array")) then .agents[]
	elif (type == "object" and (.sessions | type == "array")) then .sessions[]
	else error("unexpected root type")
	end
) |
if type != "object" then
	"malformed\u0000\u0000\u0000false\u0000{}\u0000"
else
	(if (.cwd | type) == "string" then .cwd else "" end) as $cwd |
	"keep\u0000\($cwd)\u0000\u0000false\u0000" + tojson + "\u0000"
end
EOF

read -r -d '' CLAUDE_NORM_JQ <<'EOF' || true
(clean_nonempty($row.state)) as $raw_state |
(clean_nonempty($row.status)) as $raw_status |
(clean_nonempty($row.waitingFor)) as $raw_wait |
($row.pid // null) as $raw_pid |
(to_rfc3339_ms($row.startedAt)) as $started_at |

(clean_nonempty($row.sessionId)) as $sid |
(clean_nonempty($row.id)) as $short_id |

([
	(if $sid != null then {provider: "claude-native", id: $sid, kind: "session_id", namespace: $namespace} else empty end),
	(if $short_id != null and $short_id != $sid then {provider: "claude-native", id: $short_id, kind: "short_id", namespace: $namespace} else empty end)
]) as $identities |

(if $sid != null then "claude-native:\($sid)"
 elif $short_id != null then "claude-native:\($short_id)"
 else null end) as $canon_id |

(($identities | length) > 0) as $selectable |
(if $selectable then $identities else [{provider: "claude-native", id: "unselectable", kind: "unselectable", namespace: $namespace}] end) as $final_identities |

(
	if $raw_state == "stopped" then
		(if $raw_status == null and (($raw_pid | type) != "number" or $raw_pid <= 0) then "exited" else "unknown" end)
	elif ($raw_status == "busy" or $raw_status == "idle" or $raw_status == "waiting") then "alive"
	elif ($raw_pid | type) == "number" and $raw_pid > 0 then "alive"
	else "unknown"
	end
) as $proc_status |

(
	if $raw_wait == null then null
	elif ($raw_wait | ascii_downcase) == "permission prompt" then "permission_prompt"
	elif ($raw_wait | ascii_downcase) == "sandbox request" then "sandbox_request"
	elif ($raw_wait | ascii_downcase) == "input needed" then "input_needed"
	elif ($raw_wait | ascii_downcase) == "worker request" then "worker_request"
	elif ($raw_wait | ascii_downcase) == "dialog open" then "dialog_open"
	else "other"
	end
) as $wait_reason |

(($raw_state == null) or ($raw_state == "working" or $raw_state == "blocked" or $raw_state == "done" or $raw_state == "failed" or $raw_state == "stopped")) as $state_known |
(($raw_status == null) or ($raw_status == "busy" or $raw_status == "idle" or $raw_status == "waiting")) as $status_known |
(($raw_state == "done" or $raw_state == "failed" or $raw_state == "stopped") and ($raw_status == "busy" or $raw_status == "waiting")) as $contradictory |

(
	if ($state_known | not) or ($status_known | not) or $contradictory then
		{sess: "unknown", outcome: "unknown", wait: null}
	elif $raw_state == "working" then
		{sess: "running", outcome: "in_progress", wait: null}
	elif $raw_state == "blocked" then
		if $wait_reason == "permission_prompt" or $wait_reason == "sandbox_request" then
			{sess: "waiting_for_approval", outcome: "in_progress", wait: $wait_reason}
		elif $wait_reason == "input_needed" then
			{sess: "waiting_for_input", outcome: "in_progress", wait: $wait_reason}
		else
			{sess: "blocked", outcome: "unknown", wait: $wait_reason}
		end
	elif $raw_state == "done" then
		{sess: (if $proc_status == "alive" then "idle" else "unknown" end), outcome: "succeeded", wait: null}
	elif $raw_state == "failed" then
		{sess: "error", outcome: "failed", wait: null}
	elif $raw_state == "stopped" then
		{sess: "stopped", outcome: "unknown", wait: null}
	elif $raw_status == "busy" then
		{sess: "running", outcome: "in_progress", wait: null}
	elif $raw_status == "waiting" then
		if $wait_reason == "permission_prompt" or $wait_reason == "sandbox_request" then
			{sess: "waiting_for_approval", outcome: "unknown", wait: $wait_reason}
		elif $wait_reason == "input_needed" then
			{sess: "waiting_for_input", outcome: "unknown", wait: $wait_reason}
		else
			{sess: "blocked", outcome: "unknown", wait: $wait_reason}
		end
	elif $raw_status == "idle" then
		{sess: "idle", outcome: "unknown", wait: null}
	else
		{sess: "unknown", outcome: "unknown", wait: null}
	end
) as $norm |

([
	(if ($state_known | not) or ($status_known | not) then {code: "unknown_native_state", message: "Unrecognized native state or status value mapped to unknown.", provider: "claude-native"} else empty end),
	(if $contradictory then {code: "conflicting_evidence", message: "Contradictory terminal state and active status reported by provider.", provider: "claude-native"} else empty end)
]) as $row_diags |

([
	(if $raw_state != null then {provider: "claude-native", dimension: "session_status", field: "state", value: $raw_state, freshness: "current", confidence: "high", observed_at: $observed_at} else empty end),
	(if $raw_status != null then {provider: "claude-native", dimension: "session_status", field: "status", value: $raw_status, freshness: "current", confidence: "high", observed_at: $observed_at} else empty end),
	(if $proc_status != "unknown" then {provider: "claude-native", dimension: "process_status", field: "process", value: $proc_status, freshness: "current", confidence: (if $raw_status != null then "high" else "medium" end), observed_at: $observed_at} else empty end),
	(if $norm.outcome != "unknown" then {provider: "claude-native", dimension: "execution_outcome", field: "state", value: $norm.outcome, freshness: "current", confidence: "high", observed_at: $observed_at} else empty end)
]) as $ev |

{
	id: $canon_id,
	selectable: $selectable,
	agent: "claude-code",
	identities: $final_identities,
	execution_host: {kind: "local", id: null},
	workspace: {
		relationship: $ws.relationship,
		relative_path: $ws.relative_path,
		branch: $ws.branch
	},
	session_status: $norm.sess,
	process_status: $proc_status,
	execution: {id: null, outcome: $norm.outcome},
	task: {id: null, status: "unknown"},
	deliverable_status: "unknown",
	waiting_reason: $norm.wait,
	started_at: $started_at,
	observed_at: $observed_at,
	last_activity_at: null,
	evidence: $ev,
	diagnostics: $row_diags
}
EOF

provider_claude_observe() {
	local is_selected="$1"
	local scope="$2"
	local include_finished="$3"
	local deadline_mono="$4"
	local sanitized_path="$5"
	local providers_file="$6"
	local obs_file="$7"

	if [[ ${is_selected} -eq 0 ]]; then
		emit_provider_report "${providers_file}" "claude-native" "not_selected" "null" "none" "false" "${CLAUDE_SCOPES_JSON}" "true" "false" "[]"
		return 0
	fi

	local claude_bin=""
	if ! claude_bin="$(resolve_trusted_bin "claude" "${sanitized_path}")"; then
		emit_provider_report "${providers_file}" "claude-native" "not_installed" "null" "none" "false" "${CLAUDE_SCOPES_JSON}" "true" "false" \
			'[{"code":"runtime_unavailable","message":"Trusted claude executable not found on PATH.","provider":"claude-native"}]'
		return 0
	fi

	local out_tmp err_tmp diags_file
	out_tmp="$(make_temp_file)"
	err_tmp="$(make_temp_file)"
	diags_file="$(make_temp_file)"

	probe_provider_version "claude-native" "${claude_bin}" "${deadline_mono}" "${out_tmp}" "${err_tmp}" \
		"${providers_file}" "${CLAUDE_SCOPES_JSON}" "true" 1 || return 0
	local ver_json="${PROBED_VER_JSON}"

	run_provider_cmd "${deadline_mono}" "${out_tmp}" "${err_tmp}" -- "${claude_bin}" agents --help

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_provider_report "${providers_file}" "claude-native" "timeout" "${ver_json}" "none" "false" "${CLAUDE_SCOPES_JSON}" "true" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing claude agents help.","provider":"claude-native"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]] || ! help_has_flag "${out_tmp}" "--json"; then
		emit_provider_report "${providers_file}" "claude-native" "unsupported" "${ver_json}" "none" "false" "${CLAUDE_SCOPES_JSON}" "true" "true" \
			'[{"code":"unsupported_version","message":"Installed claude CLI does not support agents --json.","provider":"claude-native"}]'
		return 0
	fi
	if [[ ${scope} == "repo" || ${scope} == "workspace" ]] && ! help_has_flag "${out_tmp}" "--cwd"; then
		emit_provider_report "${providers_file}" "claude-native" "unsupported" "${ver_json}" "none" "false" "${CLAUDE_SCOPES_JSON}" "true" "true" \
			'[{"code":"unsupported_version","message":"Installed claude CLI lacks --cwd scope filter required for repo/workspace scope.","provider":"claude-native"}]'
		return 0
	fi

	reset_provider_ctx
	PROV_ID="claude-native"
	PROV_SCOPES_JSON="${CLAUDE_SCOPES_JSON}"
	PROV_SUPPORTS_RETAINED="true"
	PROV_SCOPE_FIELD="current_config"
	[[ ${scope} == "all-local" ]] && PROV_SCOPE_FIELD="all_local"
	PROV_FAIL_STATUS="error"
	PROV_EXHAUSTIVE="false"
	PROV_VER_JSON="${ver_json}"
	PROV_EXCLUDED_NOUN="session row(s)"
	PROV_NAMESPACE="current-config"
	[[ -n ${CLAUDE_CONFIG_DIR:-} ]] && PROV_NAMESPACE="custom-config"
	PROV_UNAVAILABLE_MSG="claude agents command exited with an error."

	CLAUDE_BIN="${claude_bin}"
	CLAUDE_INC_FIN="${include_finished}"
	CLAUDE_SUPPORTS_ALL=1
	if [[ ${include_finished} == "true" ]] && ! help_has_flag "${out_tmp}" "--all"; then
		CLAUDE_SUPPORTS_ALL=0
		PROV_INIT_PARTIAL=1
		append_provider_diag "${diags_file}" "unsupported_version" "Installed claude CLI lacks --all flag; retained sessions omitted."
	fi

	PROV_BUILD_CMD_FN="claude_build_cmd"
	PROV_UNWRAP_JQ="${CLAUDE_UNWRAP_JQ}"
	PROV_NORM_JQ="${CLAUDE_NORM_JQ}"

	run_provider_collection "${scope}" "${include_finished}" "${deadline_mono}" \
		"${out_tmp}" "${err_tmp}" "${providers_file}" "${obs_file}" "${diags_file}"
}
