# shellcheck shell=bash
# OpenAI Codex App Server scoped provider adapter (codex-native - P2).
# shellcheck disable=SC2310

provider_codex_capabilities() {
	local is_selected="$1"
	local sanitized_path="$2"

	local found="false"
	if resolve_trusted_bin "codex" "${sanitized_path}" >/dev/null 2>&1; then
		found="true"
	fi

	local status="not_selected"
	if [[ ${is_selected} -eq 1 ]]; then
		status="unsupported"
	fi

	jq -cn \
		--arg status "${status}" \
		--argjson found "${found}" \
		'{
			id: "codex-native",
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
			diagnostics: (if $status == "unsupported" then [{code: "provider_not_implemented", message: "Codex App Server observational endpoint requires an explicitly verified running runtime.", provider: "codex-native"}] else [] end)
		}'
}

emit_codex_provider_report() {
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
			id: "codex-native",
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

normalize_codex_thread() {
	local thread_json="$1"
	local ws_json="$2"
	local observed_at="$3"
	local is_loaded="$4"

	jq -cn \
		--argjson th "${thread_json}" \
		--argjson ws "${ws_json}" \
		--arg observed_at "${observed_at}" \
		--argjson is_loaded "${is_loaded}" '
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

		(clean_nonempty($th.id // null)) as $tid |
		(if $tid != null then [{provider: "codex-native", id: $tid, kind: "thread_id", namespace: "codex-app-server-local"}] else [{provider: "codex-native", id: "unselectable", kind: "unselectable", namespace: "codex-app-server-local"}] end) as $identities |
		(if $tid != null then "codex-native:\($tid)" else null end) as $canon_id |

		(clean_nonempty($th.status.type // $th.status // null) // "unknown") as $st |
		(($th.status.activeFlags // []) | if type == "array" then . else [] end) as $flags |
		($flags | index("waitingOnApproval") != null) as $wait_approval |
		($flags | index("waitingOnUserInput") != null) as $wait_input |

		# Strict RFC 10.5 mapping: notLoaded MUST map to unknown, never stopped/idle/succeeded.
		(
			if $st == "notLoaded" then
				{sess: "unknown", proc: "unknown", outcome: "unknown", wait: null}
			elif $st == "idle" then
				{sess: "idle", proc: (if $is_loaded then "alive" else "unknown" end), outcome: "unknown", wait: null}
			elif $st == "systemError" then
				{sess: "error", proc: "unknown", outcome: "failed", wait: null}
			elif $st == "active" then
				if $wait_approval then
					{sess: "waiting_for_approval", proc: "alive", outcome: "in_progress", wait: "permission_prompt"}
				elif $wait_input then
					{sess: "waiting_for_input", proc: "alive", outcome: "in_progress", wait: "input_needed"}
				else
					{sess: "running", proc: "alive", outcome: "in_progress", wait: null}
				end
			else
				{sess: "unknown", proc: "unknown", outcome: "unknown", wait: null}
			end
		) as $norm |

		(
			[
				{provider: "codex-native", dimension: "session_status", field: "status.type", value: $st, freshness: "current", confidence: (if $st == "notLoaded" then "low" else "high" end), observed_at: $observed_at},
				(if $norm.proc != "unknown" then {provider: "codex-native", dimension: "process_status", field: "loaded", value: $norm.proc, freshness: "current", confidence: "high", observed_at: $observed_at} else empty end),
				(if $norm.outcome != "unknown" then {provider: "codex-native", dimension: "execution_outcome", field: "status.type", value: $norm.outcome, freshness: "current", confidence: "high", observed_at: $observed_at} else empty end)
			]
		) as $ev |

		{
			id: $canon_id,
			selectable: ($tid != null),
			agent: "codex",
			identities: $identities,
			execution_host: {kind: "local", id: null},
			workspace: {
				relationship: $ws.relationship,
				relative_path: $ws.relative_path,
				branch: $ws.branch
			},
			session_status: $norm.sess,
			process_status: $norm.proc,
			execution: {id: null, outcome: $norm.outcome},
			task: {id: null, status: "unknown"},
			deliverable_status: "unknown",
			waiting_reason: $norm.wait,
			started_at: (to_rfc3339_any($th.createdAt // null)),
			observed_at: $observed_at,
			last_activity_at: null,
			evidence: $ev,
			diagnostics: (if ($st != "notLoaded" and $norm.sess == "unknown") then [{code: "unknown_native_state", message: "Unrecognized Codex App Server thread state mapped to unknown.", provider: "codex-native"}] else [] end)
		}
	'
}

provider_codex_observe() {
	local is_selected="$1"
	local scope="$2"
	local include_finished="$3"
	local deadline_mono="$4"
	local sanitized_path="$5"
	local providers_file="$6"
	local obs_file="$7"

	if [[ ${is_selected} -eq 0 ]]; then
		emit_codex_provider_report "${providers_file}" "not_selected" "null" "none" "false" "false" "[]"
		return 0
	fi

	local codex_bin=""
	if ! codex_bin="$(resolve_trusted_bin "codex" "${sanitized_path}")"; then
		emit_codex_provider_report "${providers_file}" "unsupported" "null" "none" "false" "false" \
			'[{"code":"provider_not_implemented","message":"Codex CLI not found and Codex App Server endpoint is not configured.","provider":"codex-native"}]'
		return 0
	fi

	local out_tmp err_tmp budget
	out_tmp="$(make_temp_file)"
	err_tmp="$(make_temp_file)"

	budget="$(provider_budget_secs "${deadline_mono}")"
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_tmp}" "${err_tmp}" -- "${codex_bin}" --version

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_codex_provider_report "${providers_file}" "timeout" "null" "none" "false" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing codex version.","provider":"codex-native"}]'
		return 0
	fi

	local ver_json="null"
	if [[ ${RUNNER_EXIT_CODE} -eq 0 ]]; then
		local raw_ver="" clean_ver=""
		IFS= read -r raw_ver <"${out_tmp}" || true
		clean_ver="$(sanitize_display_str "${raw_ver}")"
		clean_ver="${clean_ver:0:64}"
		[[ -n ${clean_ver} ]] && ver_json="$(jq -cn --arg v "${clean_ver}" '$v')"
	fi

	# Probe read-only app-server status capability without starting a new server.
	budget="$(provider_budget_secs "${deadline_mono}")"
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_tmp}" "${err_tmp}" -- "${codex_bin}" app-server --help

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_codex_provider_report "${providers_file}" "timeout" "${ver_json}" "none" "false" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing codex app-server help.","provider":"codex-native"}]'
		return 0
	fi

	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]] || ! help_has_flag "${out_tmp}" "--observe-json"; then
		emit_codex_provider_report "${providers_file}" "unsupported" "${ver_json}" "none" "false" "true" \
			'[{"code":"provider_not_implemented","message":"Installed codex CLI lacks verified non-mutating app-server observational client.","provider":"codex-native"}]'
		return 0
	fi

	if [[ ${scope} == "repo" || ${scope} == "workspace" ]]; then
		if ! help_has_flag "${out_tmp}" "--cwd"; then
			emit_codex_provider_report "${providers_file}" "unsupported" "${ver_json}" "none" "false" "true" \
				'[{"code":"unsupported_version","message":"Codex observational client lacks --cwd scope filter.","provider":"codex-native"}]'
			return 0
		fi
	fi

	local -a query_roots=()
	if [[ ${scope} == "all-local" ]]; then
		query_roots+=("")
	else
		query_roots=("${SCOPE_WORKTREE_ROOTS[@]}")
	fi

	local -a diags_arr=()
	local had_ok=0 had_partial=0 had_error=0 had_timeout=0 excluded_unscoped=0 total_rows=0
	local root=""
	for root in "${query_roots[@]}"; do
		budget="$(provider_budget_secs "${deadline_mono}")"
		if [[ ${budget} -le 0 ]]; then
			had_timeout=1
			diags_arr+=('{"code":"deadline_exceeded","message":"Collector budget exhausted querying Codex App Server.","provider":"codex-native"}')
			break
		fi

		local -a cmd=("${codex_bin}" "app-server" "--observe-json" "--include-turns=false")
		[[ -n ${root} ]] && cmd+=("--cwd" "${root}")

		run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
			"${out_tmp}" "${err_tmp}" -- "${cmd[@]}"

		if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
			had_timeout=1
			diags_arr+=('{"code":"deadline_exceeded","message":"Timed out reading Codex App Server threads.","provider":"codex-native"}')
			continue
		fi
		if [[ ${RUNNER_STDOUT_TRUNCATED} -eq 1 ]]; then
			had_partial=1
			diags_arr+=('{"code":"output_limit","message":"Codex App Server output exceeded 5 MiB cap.","provider":"codex-native"}')
			continue
		fi
		if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
			had_error=1
			diags_arr+=('{"code":"runtime_unavailable","message":"Codex App Server runtime is not running or returned an error.","provider":"codex-native"}')
			continue
		fi

		local parsed_tmp loaded_json
		parsed_tmp="$(make_temp_file)"
		if ! jq -e '((.result.data? // .data?) | type == "array")' "${out_tmp}" >/dev/null 2>&1; then
			had_error=1
			diags_arr+=('{"code":"invalid_response","message":"Codex App Server returned malformed thread list JSON.","provider":"codex-native"}')
			continue
		fi

		loaded_json="$(jq -c '(.result.loadedIds? // .loadedIds? // [])' "${out_tmp}")"
		jq -c '(.result.data? // .data?)[]' "${out_tmp}" >"${parsed_tmp}"

		had_ok=1
		local observed_at
		observed_at="$(utc_now_rfc3339)"

		local th_json=""
		while IFS= read -r th_json; do
			[[ -z ${th_json} ]] && continue
			if ! jq -e 'type == "object"' <<<"${th_json}" >/dev/null 2>&1; then
				had_partial=1
				continue
			fi
			if [[ ${include_finished} != "true" ]] && jq -e '(.status.type // .status) == "notLoaded"' <<<"${th_json}" >/dev/null 2>&1; then
				:
			fi
			if [[ ${total_rows} -ge ${AGENT_STATUS_MAX_RECORDS} ]]; then
				had_partial=1
				diags_arr+=('{"code":"output_limit","message":"Record cap reached for codex-native.","provider":"codex-native"}')
				break 2
			fi

			local row_cwd="" row_branch="" ws_json="" auth=""
			row_cwd="$(jq -r 'if (.cwd | type) == "string" then .cwd else "" end' <<<"${th_json}")"
			row_branch="$(jq -r 'if (.gitInfo.branch? | type) == "string" then .gitInfo.branch else "" end' <<<"${th_json}")"
			ws_json="$(classify_session_workspace "${row_cwd}" "${row_branch}")"
			auth="$(jq -r '.authorized' <<<"${ws_json}")"
			if [[ ${auth} != "true" ]]; then
				excluded_unscoped=$((excluded_unscoped + 1))
				continue
			fi

			local is_loaded="false" th_id=""
			th_id="$(jq -r '.id // ""' <<<"${th_json}")"
			if [[ -n ${th_id} ]] && jq -ne --arg id "${th_id}" --argjson loaded "${loaded_json}" '($loaded | index($id)) != null' >/dev/null 2>&1; then
				is_loaded="true"
			fi

			normalize_codex_thread "${th_json}" "${ws_json}" "${observed_at}" "${is_loaded}" >>"${obs_file}"
			total_rows=$((total_rows + 1))
		done <"${parsed_tmp}"
	done

	if [[ ${excluded_unscoped} -gt 0 ]]; then
		had_partial=1
		diags_arr+=("$(jq -cn --argjson n "${excluded_unscoped}" '{code:"scope_unresolved",message:("Excluded \($n) out-of-scope Codex thread(s)."),provider:"codex-native"}')")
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
		final_status="unavailable"
	fi

	local scope_field="${scope}"
	[[ ${scope} == "all-local" ]] && scope_field="all_local"
	[[ ${final_status} != "ok" && ${final_status} != "partial" ]] && scope_field="none"

	local diags_json="[]"
	if [[ ${#diags_arr[@]} -gt 0 ]]; then
		diags_json="$(printf '%s\n' "${diags_arr[@]}" | jq -s 'unique_by(.code + ":" + .message)')"
	fi

	emit_codex_provider_report "${providers_file}" "${final_status}" "${ver_json}" "${scope_field}" "false" "true" "${diags_json}"
}
