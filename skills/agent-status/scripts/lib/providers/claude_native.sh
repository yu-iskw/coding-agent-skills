# shellcheck shell=bash
# Claude Code native provider adapter (claude-native - P0).
# shellcheck disable=SC2310

provider_claude_capabilities() {
	local is_selected="$1"
	local sanitized_path="$2"

	local found="false"
	if resolve_trusted_bin "claude" "${sanitized_path}" >/dev/null 2>&1; then
		found="true"
	fi

	local status="not_selected"
	if [[ ${is_selected} -eq 1 ]]; then
		status="ok"
	fi

	jq -cn \
		--arg status "${status}" \
		--argjson found "${found}" \
		'{
			id: "claude-native",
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

emit_claude_provider_report() {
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
			id: "claude-native",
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

normalize_claude_row() {
	local row_json="$1"
	local ws_json="$2"
	local observed_at="$3"
	local namespace="$4"

	jq -cn \
		--argjson row "${row_json}" \
		--argjson ws "${ws_json}" \
		--arg observed_at "${observed_at}" \
		--arg namespace "${namespace}" '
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

		def to_rfc3339_ms($ms):
			if ($ms | type) == "number" and $ms > 0 and $ms < 4102444800000 then
				(($ms / 1000) | floor | strftime("%Y-%m-%dT%H:%M:%SZ"))
			else
				null
			end;

		(clean_nonempty($row.state // null)) as $raw_state |
		(clean_nonempty($row.status // null)) as $raw_status |
		(clean_nonempty($row.waitingFor // null)) as $raw_wait |
		($row.pid // null) as $raw_pid |
		(to_rfc3339_ms($row.startedAt // null)) as $started_at |

		(clean_nonempty($row.sessionId // null)) as $sid |
		(clean_nonempty($row.id // null)) as $short_id |

		(
			[
				(if $sid != null then {provider: "claude-native", id: $sid, kind: "session_id", namespace: $namespace} else empty end),
				(if $short_id != null and $short_id != $sid then {provider: "claude-native", id: $short_id, kind: "short_id", namespace: $namespace} else empty end)
			]
		) as $identities |

		(if $sid != null then "claude-native:\($sid)"
		 elif $short_id != null then "claude-native:\($short_id)"
		 else null end) as $canon_id |

		(($identities | length) > 0) as $selectable |
		(if $selectable then $identities else [{provider: "claude-native", id: "unselectable", kind: "unselectable", namespace: $namespace}] end) as $final_identities |

		# Process liveness evidence
		(
			if ($raw_status == "busy" or $raw_status == "idle" or $raw_status == "waiting") then "alive"
			elif ($raw_pid | type) == "number" and $raw_pid > 0 then "alive"
			elif ($raw_state == "stopped" and $raw_status == null and $raw_pid == null) then "exited"
			else "unknown"
			end
		) as $proc_status |

		# Waiting reason mapping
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

		# Validate known enums and contradictions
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

		(
			[
				(if ($state_known | not) or ($status_known | not) then {code: "unknown_native_state", message: "Unrecognized native state or status value mapped to unknown.", provider: "claude-native"} else empty end),
				(if $contradictory then {code: "conflicting_evidence", message: "Contradictory terminal state and active status reported by provider.", provider: "claude-native"} else empty end)
			]
		) as $row_diags |

		(
			[
				(if $raw_state != null then {provider: "claude-native", dimension: "session_status", field: "state", value: $raw_state, freshness: "current", confidence: "high", observed_at: $observed_at} else empty end),
				(if $raw_status != null then {provider: "claude-native", dimension: "session_status", field: "status", value: $raw_status, freshness: "current", confidence: "high", observed_at: $observed_at} else empty end),
				(if $proc_status != "unknown" then {provider: "claude-native", dimension: "process_status", field: "process", value: $proc_status, freshness: "current", confidence: (if $raw_status != null then "high" else "medium" end), observed_at: $observed_at} else empty end),
				(if $norm.outcome != "unknown" then {provider: "claude-native", dimension: "execution_outcome", field: "state", value: $norm.outcome, freshness: "current", confidence: "high", observed_at: $observed_at} else empty end)
			]
		) as $ev |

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
	'
}

provider_claude_observe() {
	local is_selected="$1"
	local scope="$2"
	local include_finished="$3"
	local deadline_mono="$4"
	local sanitized_path="$5"
	local providers_file="$6"
	local obs_file="$7"

	if [[ ${is_selected} -eq 0 ]]; then
		emit_claude_provider_report "${providers_file}" "not_selected" "null" "none" "false" "false" "[]"
		return 0
	fi

	local claude_bin=""
	if ! claude_bin="$(resolve_trusted_bin "claude" "${sanitized_path}")"; then
		emit_claude_provider_report "${providers_file}" "not_installed" "null" "none" "false" "false" \
			'[{"code":"runtime_unavailable","message":"Trusted claude executable not found on PATH.","provider":"claude-native"}]'
		return 0
	fi

	local out_tmp err_tmp budget
	out_tmp="$(make_temp_file)"
	err_tmp="$(make_temp_file)"

	# Probe 1: claude --version
	budget="$(provider_budget_secs "${deadline_mono}")"
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_tmp}" "${err_tmp}" -- "${claude_bin}" --version

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_claude_provider_report "${providers_file}" "timeout" "null" "none" "false" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing claude version.","provider":"claude-native"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
		emit_claude_provider_report "${providers_file}" "unsupported" "null" "none" "false" "true" \
			'[{"code":"unsupported_version","message":"Failed to probe claude version noninteractively.","provider":"claude-native"}]'
		return 0
	fi

	local raw_ver="" clean_ver="" ver_json="null"
	IFS= read -r raw_ver <"${out_tmp}" || true
	clean_ver="$(sanitize_display_str "${raw_ver}")"
	clean_ver="${clean_ver:0:64}"
	[[ -n ${clean_ver} ]] && ver_json="$(jq -cn --arg v "${clean_ver}" '$v')"

	# Probe 2: claude agents --help
	budget="$(provider_budget_secs "${deadline_mono}")"
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_tmp}" "${err_tmp}" -- "${claude_bin}" agents --help

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_claude_provider_report "${providers_file}" "timeout" "${ver_json}" "none" "false" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing claude agents help.","provider":"claude-native"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]] || ! help_has_flag "${out_tmp}" "--json"; then
		emit_claude_provider_report "${providers_file}" "unsupported" "${ver_json}" "none" "false" "true" \
			'[{"code":"unsupported_version","message":"Installed claude CLI does not support agents --json.","provider":"claude-native"}]'
		return 0
	fi

	if [[ ${scope} == "repo" || ${scope} == "workspace" ]]; then
		if ! help_has_flag "${out_tmp}" "--cwd"; then
			emit_claude_provider_report "${providers_file}" "unsupported" "${ver_json}" "none" "false" "true" \
				'[{"code":"unsupported_version","message":"Installed claude CLI lacks --cwd scope filter required for repo/workspace scope.","provider":"claude-native"}]'
			return 0
		fi
	fi

	local -a diags_arr=()
	local supports_all=1
	if [[ ${include_finished} == "true" ]] && ! help_has_flag "${out_tmp}" "--all"; then
		supports_all=0
		diags_arr+=('{"code":"unsupported_version","message":"Installed claude CLI lacks --all flag; retained sessions omitted.","provider":"claude-native"}')
	fi

	local -a query_roots=()
	if [[ ${scope} == "all-local" ]]; then
		query_roots+=("")
	else
		query_roots=("${SCOPE_WORKTREE_ROOTS[@]}")
	fi

	local namespace="current-config"
	if [[ -n ${CLAUDE_CONFIG_DIR:-} ]]; then
		namespace="custom-config"
	fi

	local had_ok=0 had_partial=0 had_error=0 had_timeout=0 excluded_unscoped=0 total_rows=0
	local root=""
	for root in "${query_roots[@]}"; do
		budget="$(provider_budget_secs "${deadline_mono}")"
		if [[ ${budget} -le 0 ]]; then
			had_timeout=1
			diags_arr+=('{"code":"deadline_exceeded","message":"Collector budget exhausted before querying all worktree roots.","provider":"claude-native"}')
			break
		fi

		local -a cmd=("${claude_bin}" "agents" "--json")
		if [[ ${include_finished} == "true" && ${supports_all} -eq 1 ]]; then
			cmd+=("--all")
		fi
		if [[ -n ${root} ]]; then
			cmd+=("--cwd" "${root}")
		fi

		run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
			"${out_tmp}" "${err_tmp}" -- "${cmd[@]}"

		if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
			had_timeout=1
			diags_arr+=('{"code":"deadline_exceeded","message":"Timed out waiting for claude agents output.","provider":"claude-native"}')
			continue
		fi
		if [[ ${RUNNER_STDOUT_TRUNCATED} -eq 1 ]]; then
			had_partial=1
			diags_arr+=('{"code":"output_limit","message":"claude agents stdout exceeded 5 MiB cap; output truncated.","provider":"claude-native"}')
			continue
		fi
		if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
			had_error=1
			diags_arr+=('{"code":"execution_error","message":"claude agents command exited with an error.","provider":"claude-native"}')
			continue
		fi

		local rows_tmp
		rows_tmp="$(make_temp_file)"
		if ! jq -c '
			if type == "array" then .[]
			elif (type == "object" and (.agents | type == "array")) then .agents[]
			elif (type == "object" and (.sessions | type == "array")) then .sessions[]
			else error("unexpected root type")
			end
		' "${out_tmp}" >"${rows_tmp}" 2>/dev/null; then
			had_error=1
			diags_arr+=('{"code":"invalid_response","message":"claude agents returned malformed or incompatible JSON.","provider":"claude-native"}')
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
				diags_arr+=('{"code":"invalid_response","message":"Skipped malformed non-object session row from claude-native.","provider":"claude-native"}')
				continue
			fi
			if [[ ${total_rows} -ge ${AGENT_STATUS_MAX_RECORDS} ]]; then
				had_partial=1
				diags_arr+=('{"code":"output_limit","message":"Record cap reached for claude-native.","provider":"claude-native"}')
				break 2
			fi

			local row_cwd="" ws_json="" auth=""
			row_cwd="$(jq -r 'if (.cwd | type) == "string" then .cwd else "" end' <<<"${row_json}")"
			ws_json="$(classify_session_workspace "${row_cwd}" "")"
			auth="$(jq -r '.authorized' <<<"${ws_json}")"
			if [[ ${auth} != "true" ]]; then
				excluded_unscoped=$((excluded_unscoped + 1))
				continue
			fi

			normalize_claude_row "${row_json}" "${ws_json}" "${observed_at}" "${namespace}" >>"${obs_file}"
			total_rows=$((total_rows + 1))
		done <"${rows_tmp}"
	done

	if [[ ${excluded_unscoped} -gt 0 ]]; then
		had_partial=1
		diags_arr+=("$(jq -cn --argjson n "${excluded_unscoped}" '{code:"scope_unresolved",message:("Excluded \($n) out-of-scope or pathless session row(s)."),provider:"claude-native"}')")
	fi

	local final_status="ok"
	if [[ ${had_ok} -eq 1 ]]; then
		if [[ ${had_partial} -eq 1 || ${had_error} -eq 1 || ${had_timeout} -eq 1 || ${supports_all} -eq 0 ]]; then
			final_status="partial"
		else
			final_status="ok"
		fi
	elif [[ ${had_timeout} -eq 1 ]]; then
		final_status="timeout"
	else
		final_status="error"
	fi

	local scope_field="current_config"
	if [[ ${scope} == "all-local" ]]; then
		scope_field="all_local"
	elif [[ ${final_status} != "ok" && ${final_status} != "partial" ]]; then
		scope_field="none"
	fi

	local diags_json="[]"
	if [[ ${#diags_arr[@]} -gt 0 ]]; then
		diags_json="$(printf '%s\n' "${diags_arr[@]}" | jq -s 'unique_by(.code + ":" + .message)')"
	fi

	emit_claude_provider_report "${providers_file}" "${final_status}" "${ver_json}" "${scope_field}" "false" "true" "${diags_json}"
}
