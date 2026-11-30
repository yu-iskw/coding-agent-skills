# shellcheck shell=bash
# Orca local runtime provider adapter (orca - P1).
# shellcheck disable=SC2310

provider_orca_capabilities() {
	local is_selected="$1"
	local sanitized_path="$2"

	local found="false"
	if resolve_trusted_bin "orca" "${sanitized_path}" >/dev/null 2>&1; then
		found="true"
	fi

	local status="not_selected"
	[[ ${is_selected} -eq 1 ]] && status="ok"

	jq -cn \
		--arg status "${status}" \
		--argjson found "${found}" \
		'{
			id: "orca",
			status: $status,
			version: null,
			scope: "none",
			exhaustive: false,
			capabilities: {
				supported_scopes: ["repo", "workspace", "all-local"],
				supports_retained: true,
				executable_found: $found,
				implemented: true
			},
			diagnostics: []
		}'
}

emit_orca_provider_report() {
	local providers_file="$1"
	local status="$2"
	local version_json="$3"
	local scope_val="$4"
	local exhaustive="$5"
	local found="$6"
	local diags_json="$7"

	jq -cn \
		--arg status "${status}" \
		--argjson version "${version_json}" \
		--arg scope "${scope_val}" \
		--argjson exhaustive "${exhaustive}" \
		--argjson found "${found}" \
		--argjson diags "${diags_json}" \
		'{
			id: "orca",
			status: $status,
			version: $version,
			scope: $scope,
			exhaustive: $exhaustive,
			capabilities: {
				supported_scopes: ["repo", "workspace", "all-local"],
				supports_retained: true,
				executable_found: $found,
				implemented: true
			},
			diagnostics: $diags
		}' >>"${providers_file}"
}

normalize_orca_row() {
	local row_json="$1"
	local ws_json="$2"
	local observed_at="$3"
	local namespace="$4"
	local task_map_json="$5"

	jq -cn \
		--argjson row "${row_json}" \
		--argjson ws "${ws_json}" \
		--arg observed_at "${observed_at}" \
		--arg namespace "${namespace}" \
		--argjson task_map "${task_map_json}" '
		def sanitize:
			tostring
			| gsub("\u001b\\[[0-9;?]*[ -/]*[@-~]"; "")
			| gsub("\u001b\\][^\u0007\u001b]*(\u0007|\u001b\\\\)"; "")
			| gsub("[\u0000-\u001f\u007f]"; " ")
			| gsub("[\u200e\u200f\u202a-\u202e\u2066-\u2069]"; "")
			| gsub("  +"; " ")
			| sub("^ +"; "")
			| sub(" +$"; "");

		def clean_nonempty($v):
			if ($v | type) == "string" then
				($v | sanitize | if length > 0 then . else null end)
			else
				null
			end;

		def to_rfc3339_any($val):
			if ($val | type) == "string" then
				($val | sanitize) as $s |
				if ($s | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$")) then
					(if ($s | test("Z$")) then
						(try (($s | fromdateiso8601) | strftime("%Y-%m-%dT%H:%M:%SZ")) catch null)
					 else $s end)
				else null end
			elif ($val | type) == "number" and $val > 0 and $val < 4102444800000 then
				(if $val > 4102444800 then (($val / 1000) | floor | strftime("%Y-%m-%dT%H:%M:%SZ"))
				 else ($val | floor | strftime("%Y-%m-%dT%H:%M:%SZ")) end)
			else null end;

		(
			(clean_nonempty($row.agent // null) // clean_nonempty($row.agentType // null) // clean_nonempty($row.kind // null) // "unknown")
			| ascii_downcase
		) as $agent_name |

		(clean_nonempty($row.terminalId // $row.id // null)) as $term_id |
		(clean_nonempty($row.nativeSessionId // $row.sessionId // null)) as $native_sid |
		(clean_nonempty($row.nativeProvider // null) //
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

		((clean_nonempty($row.state // $row.status // null) // "unknown") | ascii_downcase) as $st |
		((clean_nonempty($row.waitingFor // null)) | if . != null then ascii_downcase else null end) as $wf |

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

		(clean_nonempty($row.taskId // null)) as $tid |
		(if $tid != null and ($task_map[$tid] // null) != null then ($task_map[$tid] | ascii_downcase)
		 else (clean_nonempty($row.taskStatus // null) // "unknown" | ascii_downcase) end) as $raw_tstatus |
		(if ($raw_tstatus == "pending" or $raw_tstatus == "in_progress" or $raw_tstatus == "succeeded" or $raw_tstatus == "failed" or $raw_tstatus == "cancelled") then $raw_tstatus else "unknown" end) as $task_status |

		(to_rfc3339_any($row.observedAt // null) // $observed_at) as $row_obs |
		(to_rfc3339_any($row.startedAt // null)) as $started_at |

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
			execution: {id: clean_nonempty($row.dispatchId // null), outcome: "unknown"},
			task: {id: $tid, status: $task_status},
			deliverable_status: "unknown",
			waiting_reason: $wait_reason,
			started_at: $started_at,
			observed_at: $row_obs,
			last_activity_at: null,
			evidence: $ev,
			diagnostics: (if $sess_status == "unknown" then [{code: "unknown_native_state", message: "Unrecognized Orca terminal state mapped to unknown.", provider: "orca"}] else [] end)
		}
	'
}

provider_orca_observe() {
	local is_selected="$1"
	local scope="$2"
	local include_finished="$3"
	local deadline_mono="$4"
	local sanitized_path="$5"
	local providers_file="$6"
	local obs_file="$7"

	if [[ ${is_selected} -eq 0 ]]; then
		emit_orca_provider_report "${providers_file}" "not_selected" "null" "none" "false" "false" "[]"
		return 0
	fi

	local orca_bin=""
	if ! orca_bin="$(resolve_trusted_bin "orca" "${sanitized_path}")"; then
		emit_orca_provider_report "${providers_file}" "not_installed" "null" "none" "false" "false" \
			'[{"code":"runtime_unavailable","message":"Trusted orca executable not found on PATH.","provider":"orca"}]'
		return 0
	fi

	local out_tmp err_tmp budget
	out_tmp="$(make_temp_file)"
	err_tmp="$(make_temp_file)"

	budget="$(provider_budget_secs "${deadline_mono}")"
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_tmp}" "${err_tmp}" -- "${orca_bin}" --version

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_orca_provider_report "${providers_file}" "timeout" "null" "none" "false" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing orca version.","provider":"orca"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
		emit_orca_provider_report "${providers_file}" "unsupported" "null" "none" "false" "true" \
			'[{"code":"unsupported_version","message":"Failed to probe orca version noninteractively.","provider":"orca"}]'
		return 0
	fi

	local raw_ver="" clean_ver="" ver_json="null"
	IFS= read -r raw_ver <"${out_tmp}" || true
	clean_ver="$(sanitize_display_str "${raw_ver}")"
	clean_ver="${clean_ver:0:64}"
	[[ -n ${clean_ver} ]] && ver_json="$(jq -cn --arg v "${clean_ver}" '$v')"

	# Probe terminal list capabilities
	budget="$(provider_budget_secs "${deadline_mono}")"
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_tmp}" "${err_tmp}" -- "${orca_bin}" terminal list --help

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_orca_provider_report "${providers_file}" "timeout" "${ver_json}" "none" "false" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing orca terminal list help.","provider":"orca"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]] || ! help_has_flag "${out_tmp}" "--json"; then
		emit_orca_provider_report "${providers_file}" "unsupported" "${ver_json}" "none" "false" "true" \
			'[{"code":"unsupported_version","message":"Installed orca CLI does not support terminal list --json.","provider":"orca"}]'
		return 0
	fi

	local has_term_host=0
	help_has_flag "${out_tmp}" "--host" && has_term_host=1

	if [[ ${scope} == "repo" || ${scope} == "workspace" ]]; then
		if ! help_has_flag "${out_tmp}" "--worktree"; then
			emit_orca_provider_report "${providers_file}" "unsupported" "${ver_json}" "none" "false" "true" \
				'[{"code":"unsupported_version","message":"Installed orca CLI lacks --worktree scope filter.","provider":"orca"}]'
			return 0
		fi
	fi

	# Probe orca status --help specifically for --host support
	local has_status_host=0
	budget="$(provider_budget_secs "${deadline_mono}")"
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_tmp}" "${err_tmp}" -- "${orca_bin}" status --help
	if [[ ${RUNNER_TIMED_OUT} -eq 0 && ${RUNNER_EXIT_CODE} -eq 0 ]] && help_has_flag "${out_tmp}" "--host"; then
		has_status_host=1
	fi

	# Check local runtime status first (never auto-start orca serve)
	budget="$(provider_budget_secs "${deadline_mono}")"
	local -a status_cmd=("${orca_bin}" "status" "--json")
	[[ ${has_status_host} -eq 1 ]] && status_cmd=("${orca_bin}" "status" "--host" "local" "--json")
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_tmp}" "${err_tmp}" -- "${status_cmd[@]}"

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_orca_provider_report "${providers_file}" "timeout" "${ver_json}" "none" "false" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out checking orca runtime status.","provider":"orca"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
		emit_orca_provider_report "${providers_file}" "unavailable" "${ver_json}" "none" "false" "true" \
			'[{"code":"runtime_unavailable","message":"Orca local runtime is not running or inaccessible.","provider":"orca"}]'
		return 0
	fi

	if ! jq -e 'type == "object"' "${out_tmp}" >/dev/null 2>&1; then
		emit_orca_provider_report "${providers_file}" "error" "${ver_json}" "none" "false" "true" \
			'[{"code":"invalid_response","message":"orca status returned invalid JSON.","provider":"orca"}]'
		return 0
	fi

	local runtime_running="" host_scope="" runtime_id="local" omitted_count=0 remote_count=0
	runtime_running="$(jq -r 'if (.running == false or .status == "stopped" or .status == "unavailable") then "false" else "true" end' "${out_tmp}")"
	if [[ ${runtime_running} == "false" ]]; then
		emit_orca_provider_report "${providers_file}" "unavailable" "${ver_json}" "none" "false" "true" \
			'[{"code":"runtime_unavailable","message":"Orca local runtime is stopped.","provider":"orca"}]'
		return 0
	fi

	# Strict local-only host scope check: never default unknown hostScope to local,
	# never skip check when --host is advertised, and never allow remoteHosts.
	host_scope="$(jq -r '(.hostScope // .host // "unknown") | tostring' "${out_tmp}")"
	remote_count="$(jq -r '(.remoteHosts // [] | length)' "${out_tmp}")"
	if [[ ${host_scope} != "local" || ${remote_count} -gt 0 ]]; then
		emit_orca_provider_report "${providers_file}" "not_authorized" "${ver_json}" "none" "false" "true" \
			'[{"code":"unverified_host_scope","message":"Orca runtime could not verify local-only host isolation.","provider":"orca"}]'
		return 0
	fi

	omitted_count="$(jq -r '(.omittedHosts // [] | length)' "${out_tmp}")"
	runtime_id="$(jq -r '(.runtimeId // "local") | tostring' "${out_tmp}")"
	runtime_id="$(sanitize_display_str "${runtime_id}")"
	[[ -z ${runtime_id} ]] && runtime_id="local"

	local -a diags_arr=()
	local had_partial=0 had_error=0 had_timeout=0 had_ok=0 excluded_unscoped=0 total_rows=0
	if [[ ${omitted_count} -gt 0 ]]; then
		had_partial=1
		diags_arr+=('{"code":"unverified_host_scope","message":"Remote or paired Orca hosts omitted to preserve local-only scope.","provider":"orca"}')
	fi

	# Optional task-list correlation only in all-local scope after probing help
	local task_map_json="{}"
	if [[ ${scope} == "all-local" ]]; then
		budget="$(provider_budget_secs "${deadline_mono}")"
		run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
			"${out_tmp}" "${err_tmp}" -- "${orca_bin}" orchestration task-list --help
		if [[ ${RUNNER_TIMED_OUT} -eq 0 && ${RUNNER_EXIT_CODE} -eq 0 ]] && help_has_flag "${out_tmp}" "--json"; then
			local -a task_cmd=("${orca_bin}" "orchestration" "task-list" "--json")
			help_has_flag "${out_tmp}" "--host" && task_cmd=("${orca_bin}" "orchestration" "task-list" "--host" "local" "--json")
			budget="$(provider_budget_secs "${deadline_mono}")"
			run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
				"${out_tmp}" "${err_tmp}" -- "${task_cmd[@]}"
			if [[ ${RUNNER_TIMED_OUT} -eq 0 && ${RUNNER_EXIT_CODE} -eq 0 ]]; then
				task_map_json="$(jq -c '
					(if type == "array" then . elif (type == "object" and (.tasks | type == "array")) then .tasks else [] end)
					| map(select((.id | type) == "string" and (.status | type) == "string") | {key: .id, value: .status})
					| from_entries
				' "${out_tmp}" 2>/dev/null || printf '{}')"
			fi
		fi
	fi

	local -a query_roots=()
	if [[ ${scope} == "all-local" ]]; then
		query_roots+=("")
	else
		query_roots=("${SCOPE_WORKTREE_ROOTS[@]}")
	fi

	local root=""
	for root in "${query_roots[@]}"; do
		budget="$(provider_budget_secs "${deadline_mono}")"
		if [[ ${budget} -le 0 ]]; then
			had_timeout=1
			diags_arr+=('{"code":"deadline_exceeded","message":"Collector budget exhausted querying Orca terminals.","provider":"orca"}')
			break
		fi

		local -a cmd=("${orca_bin}" "terminal" "list" "--json")
		[[ ${has_term_host} -eq 1 ]] && cmd+=("--host" "local")
		[[ -n ${root} ]] && cmd+=("--worktree" "${root}")

		run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
			"${out_tmp}" "${err_tmp}" -- "${cmd[@]}"

		if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
			had_timeout=1
			diags_arr+=('{"code":"deadline_exceeded","message":"Timed out listing Orca terminals.","provider":"orca"}')
			continue
		fi
		if [[ ${RUNNER_STDOUT_TRUNCATED} -eq 1 ]]; then
			had_partial=1
			diags_arr+=('{"code":"output_limit","message":"orca terminal list stdout exceeded 5 MiB cap.","provider":"orca"}')
			continue
		fi
		if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
			had_error=1
			diags_arr+=('{"code":"execution_error","message":"orca terminal list exited with an error.","provider":"orca"}')
			continue
		fi

		local rows_tmp
		rows_tmp="$(make_temp_file)"
		if ! jq -c '
			if type == "array" then .[]
			elif (type == "object" and (.terminals | type == "array")) then .terminals[]
			else error("unexpected root type")
			end
		' "${out_tmp}" >"${rows_tmp}" 2>/dev/null; then
			had_error=1
			diags_arr+=('{"code":"invalid_response","message":"orca terminal list returned malformed JSON.","provider":"orca"}')
			continue
		fi

		had_ok=1
		local observed_at
		observed_at="$(utc_now_rfc3339)"

		local row_json=""
		while IFS= read -r row_json; do
			[[ -z ${row_json} ]] && continue
			if ! jq -e 'type == "object"' <<<"${row_json}" >/dev/null 2>&1; then
				had_partial=1
				continue
			fi
			# Require explicit agent-type signal; ignore plain shell terminals.
			if ! jq -e '
				((.agent | type) == "string" and (.agent | length) > 0 and (.agent | ascii_downcase) != "shell") or
				((.agentType | type) == "string" and (.agentType | length) > 0 and (.agentType | ascii_downcase) != "shell") or
				((.kind | type) == "string" and ((.kind | ascii_downcase) == "agent" or (.kind | ascii_downcase) == "coding-agent"))
			' <<<"${row_json}" >/dev/null 2>&1; then
				continue
			fi
			if jq -e '(.host | type) == "string" and .host != "" and .host != "local"' <<<"${row_json}" >/dev/null 2>&1; then
				had_partial=1
				continue
			fi
			if [[ ${include_finished} != "true" ]] && jq -e '(.state == "stopped" or .status == "stopped" or .status == "exited")' <<<"${row_json}" >/dev/null 2>&1; then
				continue
			fi
			if [[ ${total_rows} -ge ${AGENT_STATUS_MAX_RECORDS} ]]; then
				had_partial=1
				diags_arr+=('{"code":"output_limit","message":"Record cap reached for orca.","provider":"orca"}')
				break 2
			fi

			local row_cwd="" row_branch="" ws_json="" auth=""
			row_cwd="$(jq -r 'if (.cwd | type) == "string" then .cwd elif (.worktree | type) == "string" then .worktree else "" end' <<<"${row_json}")"
			row_branch="$(jq -r 'if (.branch | type) == "string" then .branch else "" end' <<<"${row_json}")"
			ws_json="$(classify_session_workspace "${row_cwd}" "${row_branch}")"
			auth="$(jq -r '.authorized' <<<"${ws_json}")"
			if [[ ${auth} != "true" ]]; then
				excluded_unscoped=$((excluded_unscoped + 1))
				continue
			fi

			normalize_orca_row "${row_json}" "${ws_json}" "${observed_at}" "orca:${runtime_id}" "${task_map_json}" >>"${obs_file}"
			total_rows=$((total_rows + 1))
		done <"${rows_tmp}"
	done

	if [[ ${excluded_unscoped} -gt 0 ]]; then
		had_partial=1
		diags_arr+=("$(jq -cn --argjson n "${excluded_unscoped}" '{code:"scope_unresolved",message:("Excluded \($n) out-of-scope Orca terminal(s)."),provider:"orca"}')")
	fi

	local final_status="ok"
	if [[ ${had_ok} -eq 1 ]]; then
		if [[ ${had_partial} -eq 1 || ${had_error} -eq 1 || ${had_timeout} -eq 1 ]]; then
			final_status="partial"
		else
			final_status="ok"
		fi
	elif [[ ${had_timeout} -eq 1 ]]; then
		final_status="timeout"
	else
		final_status="error"
	fi

	local scope_field="${scope}"
	[[ ${scope} == "all-local" ]] && scope_field="all_local"
	[[ ${final_status} != "ok" && ${final_status} != "partial" ]] && scope_field="none"

	local diags_json="[]"
	if [[ ${#diags_arr[@]} -gt 0 ]]; then
		diags_json="$(printf '%s\n' "${diags_arr[@]}" | jq -s 'unique_by(.code + ":" + .message)')"
	fi

	local exhaustive="false"
	[[ ${final_status} == "ok" && ${omitted_count} -eq 0 ]] && exhaustive="true"

	emit_orca_provider_report "${providers_file}" "${final_status}" "${ver_json}" "${scope_field}" "${exhaustive}" "true" "${diags_json}"
}
