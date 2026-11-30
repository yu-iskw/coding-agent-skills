# shellcheck shell=bash
# Orca local runtime provider adapter (orca - P1).
# shellcheck disable=SC2034,SC2153,SC2310

readonly ORCA_SCOPES_JSON='["repo","workspace","all-local"]'

provider_orca_capabilities() {
	probe_provider_capabilities "orca" "orca" "$1" "$2" "${ORCA_SCOPES_JSON}" "true"
}

ORCA_BIN=""
ORCA_HAS_TERM_HOST=0

orca_build_cmd() {
	local root="$1"
	PROV_CMD=("${ORCA_BIN}" "terminal" "list" "--json")
	[[ ${ORCA_HAS_TERM_HOST} -eq 1 ]] && PROV_CMD+=("--host" "local")
	[[ -n ${root} ]] && PROV_CMD+=("--worktree" "${root}")
	return 0
}

read -r -d '' ORCA_UNWRAP_JQ <<'EOF' || true
(
	if type == "array" then .[]
	elif (type == "object" and (.terminals | type == "array")) then .terminals[]
	else error("unexpected root type")
	end
) |
if type != "object" then
	"malformed\u0000\u0000\u0000false\u0000{}\u0000"
elif ((
	((.agent | type) == "string" and (.agent | length) > 0 and (.agent | ascii_downcase) != "shell") or
	((.agentType | type) == "string" and (.agentType | length) > 0 and (.agentType | ascii_downcase) != "shell") or
	((.kind | type) == "string" and ((.kind | ascii_downcase) == "agent" or (.kind | ascii_downcase) == "coding-agent"))
) | not) then
	empty
elif ((.host | type) == "string" and .host != "" and .host != "local") then
	"remote\u0000\u0000\u0000false\u0000{}\u0000"
elif ($inc != "true" and ((.state // .status // "") | tostring | ascii_downcase | (. == "stopped" or . == "exited"))) then
	empty
else
	(if (.cwd | type) == "string" then .cwd elif (.worktree | type) == "string" then .worktree else "" end) as $cwd |
	(if (.branch | type) == "string" then .branch else "" end) as $br |
	"keep\u0000\($cwd)\u0000\($br)\u0000false\u0000" + tojson + "\u0000"
end
EOF

read -r -d '' ORCA_NORM_JQ <<'EOF' || true
$extra as $task_map |
(
	(clean_nonempty($row.agent) // clean_nonempty($row.agentType) // clean_nonempty($row.kind) // "unknown")
	| ascii_downcase
) as $agent_name |

(clean_nonempty($row.terminalId // $row.id)) as $term_id |
(clean_nonempty($row.nativeSessionId // $row.sessionId)) as $native_sid |
(clean_nonempty($row.nativeProvider) //
 (if $agent_name == "claude-code" or $agent_name == "claude" then "claude-native"
  elif $agent_name == "codex" then "codex-native"
  else "orca" end)) as $native_prov |

([
	(if $term_id != null then {provider: "orca", id: $term_id, kind: "terminal_id", namespace: $namespace} else empty end),
	(if $native_sid != null then {provider: $native_prov, id: $native_sid, kind: "session_id", namespace: "current-config"} else empty end)
]) as $identities |

(if $term_id != null then "orca:\($term_id)"
 elif $native_sid != null then "\($native_prov):\($native_sid)"
 else null end) as $canon_id |

(($identities | length) > 0) as $selectable |
(if $selectable then $identities else [{provider: "orca", id: "unselectable", kind: "unselectable", namespace: $namespace}] end) as $final_identities |

((clean_nonempty($row.state // $row.status) // "unknown") | ascii_downcase) as $st |
((clean_nonempty($row.waitingFor)) | if . != null then ascii_downcase else null end) as $wf |

(
	if $st == "running" or $st == "working" or $st == "busy" then "running"
	elif $st == "idle" then "idle"
	elif $st == "waiting_for_approval" or ($st == "waiting" and ($wf == "permission prompt" or $wf == "permission_prompt" or $wf == "sandbox request")) then "waiting_for_approval"
	elif $st == "waiting_for_input" or ($st == "waiting" and ($wf == "input needed" or $wf == "input_needed")) then "waiting_for_input"
	elif $st == "blocked" or $st == "waiting" then "blocked"
	elif $st == "stopped" or $st == "exited" then "stopped"
	elif $st == "error" or $st == "failed" then "error"
	else "unknown"
	end
) as $sess_status |

(
	if $st == "stopped" or $st == "exited" then "exited"
	elif $st == "running" or $st == "working" or $st == "busy" or $st == "idle" or $st == "blocked" or $st == "waiting" or $st == "waiting_for_approval" or $st == "waiting_for_input" then "alive"
	else "unknown"
	end
) as $proc_status |

(
	if $wf == "permission prompt" or $wf == "permission_prompt" then "permission_prompt"
	elif $wf == "sandbox request" or $wf == "sandbox_request" then "sandbox_request"
	elif $wf == "input needed" or $wf == "input_needed" then "input_needed"
	elif $wf == "worker request" or $wf == "worker_request" then "worker_request"
	elif $wf == "dialog open" or $wf == "dialog_open" then "dialog_open"
	elif $wf != null then "other"
	else null end
) as $wait_reason |

(clean_nonempty($row.taskId)) as $tid |
(if $tid != null and ($task_map[$tid] // null) != null then ($task_map[$tid] | ascii_downcase)
 else (clean_nonempty($row.taskStatus) // "unknown" | ascii_downcase) end) as $raw_tstatus |
(if ($raw_tstatus == "pending" or $raw_tstatus == "in_progress" or $raw_tstatus == "succeeded" or $raw_tstatus == "failed" or $raw_tstatus == "cancelled") then $raw_tstatus else "unknown" end) as $task_status |

(to_rfc3339_any($row.observedAt) // $observed_at) as $row_obs |
(to_rfc3339_any($row.startedAt)) as $started_at |

([
	{provider: "orca", dimension: "session_status", field: "status", value: $st, freshness: "current", confidence: "medium", observed_at: $row_obs},
	(if $proc_status != "unknown" then {provider: "orca", dimension: "process_status", field: "terminal", value: $proc_status, freshness: "current", confidence: "medium", observed_at: $row_obs} else empty end),
	(if $task_status != "unknown" then {provider: "orca", dimension: "task_status", field: "task", value: $task_status, freshness: "current", confidence: "high", observed_at: $row_obs} else empty end)
]) as $ev |

{
	id: $canon_id,
	selectable: $selectable,
	agent: (if $agent_name == "claude" then "claude-code" else $agent_name end),
	identities: $final_identities,
	execution_host: {kind: "local", id: $namespace},
	workspace: {
		relationship: $ws.relationship,
		relative_path: $ws.relative_path,
		branch: $ws.branch
	},
	session_status: $sess_status,
	process_status: $proc_status,
	execution: {id: clean_nonempty($row.dispatchId), outcome: "unknown"},
	task: {id: $tid, status: $task_status},
	deliverable_status: "unknown",
	waiting_reason: $wait_reason,
	started_at: $started_at,
	observed_at: $row_obs,
	last_activity_at: null,
	evidence: $ev,
	diagnostics: (if $sess_status == "unknown" then [{code: "unknown_native_state", message: "Unrecognized Orca terminal state mapped to unknown.", provider: "orca"}] else [] end)
}
EOF

provider_orca_observe() {
	local is_selected="$1"
	local scope="$2"
	local include_finished="$3"
	local deadline_mono="$4"
	local sanitized_path="$5"
	local providers_file="$6"
	local obs_file="$7"

	if [[ ${is_selected} -eq 0 ]]; then
		emit_provider_report "${providers_file}" "orca" "not_selected" "null" "none" "false" "${ORCA_SCOPES_JSON}" "true" "false" "[]"
		return 0
	fi

	local orca_bin=""
	if ! orca_bin="$(resolve_trusted_bin "orca" "${sanitized_path}")"; then
		emit_provider_report "${providers_file}" "orca" "not_installed" "null" "none" "false" "${ORCA_SCOPES_JSON}" "true" "false" \
			'[{"code":"runtime_unavailable","message":"Trusted orca executable not found on PATH.","provider":"orca"}]'
		return 0
	fi

	local out_tmp err_tmp diags_file
	out_tmp="$(make_temp_file)"
	err_tmp="$(make_temp_file)"
	diags_file="$(make_temp_file)"

	probe_provider_version "orca" "${orca_bin}" "${deadline_mono}" "${out_tmp}" "${err_tmp}" \
		"${providers_file}" "${ORCA_SCOPES_JSON}" "true" 1 || return 0
	local ver_json="${PROBED_VER_JSON}"

	run_provider_cmd "${deadline_mono}" "${out_tmp}" "${err_tmp}" -- "${orca_bin}" terminal list --help

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_provider_report "${providers_file}" "orca" "timeout" "${ver_json}" "none" "false" "${ORCA_SCOPES_JSON}" "true" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing orca terminal list help.","provider":"orca"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]] || ! help_has_flag "${out_tmp}" "--json"; then
		emit_provider_report "${providers_file}" "orca" "unsupported" "${ver_json}" "none" "false" "${ORCA_SCOPES_JSON}" "true" "true" \
			'[{"code":"unsupported_version","message":"Installed orca CLI does not support terminal list --json.","provider":"orca"}]'
		return 0
	fi

	local has_term_host=0
	help_has_flag "${out_tmp}" "--host" && has_term_host=1

	if [[ ${scope} == "repo" || ${scope} == "workspace" ]] && ! help_has_flag "${out_tmp}" "--worktree"; then
		emit_provider_report "${providers_file}" "orca" "unsupported" "${ver_json}" "none" "false" "${ORCA_SCOPES_JSON}" "true" "true" \
			'[{"code":"unsupported_version","message":"Installed orca CLI lacks --worktree scope filter.","provider":"orca"}]'
		return 0
	fi

	local has_status_host=0
	run_provider_cmd "${deadline_mono}" "${out_tmp}" "${err_tmp}" -- "${orca_bin}" status --help
	if [[ ${RUNNER_TIMED_OUT} -eq 0 && ${RUNNER_EXIT_CODE} -eq 0 ]] && help_has_flag "${out_tmp}" "--host"; then
		has_status_host=1
	fi

	# Check local runtime status first (never auto-start orca serve).
	local -a status_cmd=("${orca_bin}" "status" "--json")
	[[ ${has_status_host} -eq 1 ]] && status_cmd=("${orca_bin}" "status" "--host" "local" "--json")
	run_provider_cmd "${deadline_mono}" "${out_tmp}" "${err_tmp}" -- "${status_cmd[@]}"

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_provider_report "${providers_file}" "orca" "timeout" "${ver_json}" "none" "false" "${ORCA_SCOPES_JSON}" "true" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out checking orca runtime status.","provider":"orca"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
		emit_provider_report "${providers_file}" "orca" "unavailable" "${ver_json}" "none" "false" "${ORCA_SCOPES_JSON}" "true" "true" \
			'[{"code":"runtime_unavailable","message":"Orca local runtime is not running or inaccessible.","provider":"orca"}]'
		return 0
	fi

	local status_tsv=""
	if ! status_tsv="$(jq -er '
		if type != "object" then error("not_object") else
		[
			(if (.running == false or .status == "stopped" or .status == "unavailable") then "false" else "true" end),
			((.hostScope // .host // "unknown") | tostring),
			((.remoteHosts // [] | length) | tostring),
			((.omittedHosts // [] | length) | tostring),
			((.runtimeId // "local") | tostring)
		] | @tsv
		end
	' "${out_tmp}" 2>/dev/null)"; then
		emit_provider_report "${providers_file}" "orca" "error" "${ver_json}" "none" "false" "${ORCA_SCOPES_JSON}" "true" "true" \
			'[{"code":"invalid_response","message":"orca status returned invalid JSON.","provider":"orca"}]'
		return 0
	fi

	local runtime_running="" host_scope="" remote_count=0 omitted_count=0 runtime_id="local"
	IFS=$'\t' read -r runtime_running host_scope remote_count omitted_count runtime_id <<<"${status_tsv}"

	if [[ ${runtime_running} == "false" ]]; then
		emit_provider_report "${providers_file}" "orca" "unavailable" "${ver_json}" "none" "false" "${ORCA_SCOPES_JSON}" "true" "true" \
			'[{"code":"runtime_unavailable","message":"Orca local runtime is stopped.","provider":"orca"}]'
		return 0
	fi

	# Strict local-only host scope check: reject missing, remote, or non-local host scopes.
	if [[ ${host_scope} != "local" || ${remote_count} -gt 0 ]]; then
		emit_provider_report "${providers_file}" "orca" "not_authorized" "${ver_json}" "none" "false" "${ORCA_SCOPES_JSON}" "true" "true" \
			'[{"code":"unverified_host_scope","message":"Orca runtime could not verify local-only host isolation.","provider":"orca"}]'
		return 0
	fi

	runtime_id="$(sanitize_display_str "${runtime_id}")"
	[[ -z ${runtime_id} ]] && runtime_id="local"

	reset_provider_ctx
	PROV_ID="orca"
	PROV_SCOPES_JSON="${ORCA_SCOPES_JSON}"
	PROV_SUPPORTS_RETAINED="true"
	PROV_SCOPE_FIELD="${scope}"
	[[ ${scope} == "all-local" ]] && PROV_SCOPE_FIELD="all_local"
	PROV_FAIL_STATUS="error"
	PROV_EXHAUSTIVE="false"
	PROV_VER_JSON="${ver_json}"
	PROV_EXCLUDED_NOUN="Orca terminal(s)"
	PROV_NAMESPACE="orca:${runtime_id}"
	PROV_UNAVAILABLE_MSG="orca terminal list exited with an error."

	if [[ ${omitted_count} -gt 0 ]]; then
		PROV_INIT_PARTIAL=1
		append_provider_diag "${diags_file}" "unverified_host_scope" "Remote or paired Orca hosts omitted to preserve local-only scope."
	fi

	local task_map_json="{}"
	if [[ ${scope} == "all-local" ]]; then
		run_provider_cmd "${deadline_mono}" "${out_tmp}" "${err_tmp}" -- "${orca_bin}" orchestration task-list --help
		if [[ ${RUNNER_TIMED_OUT} -eq 0 && ${RUNNER_EXIT_CODE} -eq 0 ]] && help_has_flag "${out_tmp}" "--json"; then
			local -a task_cmd=("${orca_bin}" "orchestration" "task-list" "--json")
			help_has_flag "${out_tmp}" "--host" && task_cmd=("${orca_bin}" "orchestration" "task-list" "--host" "local" "--json")
			run_provider_cmd "${deadline_mono}" "${out_tmp}" "${err_tmp}" -- "${task_cmd[@]}"
			if [[ ${RUNNER_TIMED_OUT} -eq 0 && ${RUNNER_EXIT_CODE} -eq 0 ]]; then
				task_map_json="$(jq -c '
					(if type == "array" then . elif (type == "object" and (.tasks | type == "array")) then .tasks else [] end)
					| map(select((.id | type) == "string" and (.status | type) == "string") | {key: .id, value: .status})
					| from_entries
				' "${out_tmp}" 2>/dev/null || printf '{}')"
			fi
		fi
	fi

	ORCA_BIN="${orca_bin}"
	ORCA_HAS_TERM_HOST="${has_term_host}"
	PROV_EXTRA_JSON="${task_map_json}"
	PROV_BUILD_CMD_FN="orca_build_cmd"
	PROV_UNWRAP_JQ="${ORCA_UNWRAP_JQ}"
	PROV_NORM_JQ="${ORCA_NORM_JQ}"

	run_provider_collection "${scope}" "${include_finished}" "${deadline_mono}" \
		"${out_tmp}" "${err_tmp}" "${providers_file}" "${obs_file}" "${diags_file}"
}
