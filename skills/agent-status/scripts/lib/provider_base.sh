# shellcheck shell=bash
# Shared provider probe, collection loop, batch normalization, and reporting helpers.
# shellcheck disable=SC2034,SC2310

# Provider collection context (populated by each adapter before run_provider_collection):
PROV_ID=""
PROV_SCOPES_JSON="[]"
PROV_SUPPORTS_RETAINED="false"
PROV_SCOPE_FIELD="none"
PROV_FAIL_STATUS="error"
PROV_EXHAUSTIVE="false"
PROV_VER_JSON="null"
PROV_EXCLUDED_NOUN="session(s)"
PROV_NAMESPACE=""
PROV_EXTRA_JSON="{}"
PROV_BUILD_CMD_FN=""
PROV_UNWRAP_JQ=""
PROV_NORM_JQ=""
PROV_INIT_PARTIAL=0
PROV_UNAVAILABLE_MSG="Provider exited with an error."
declare -a PROV_CMD=()

reset_provider_ctx() {
	PROV_ID=""
	PROV_SCOPES_JSON="[]"
	PROV_SUPPORTS_RETAINED="false"
	PROV_SCOPE_FIELD="none"
	PROV_FAIL_STATUS="error"
	PROV_EXHAUSTIVE="false"
	PROV_VER_JSON="null"
	PROV_EXCLUDED_NOUN="session(s)"
	PROV_NAMESPACE=""
	PROV_EXTRA_JSON="{}"
	PROV_BUILD_CMD_FN=""
	PROV_UNWRAP_JQ=""
	PROV_NORM_JQ=""
	PROV_INIT_PARTIAL=0
	PROV_UNAVAILABLE_MSG="Provider exited with an error."
	PROV_CMD=()
}

run_provider_cmd() {
	local deadline_mono="$1"
	local out_file="$2"
	local err_file="$3"
	shift 3
	[[ ${1:-} == "--" ]] && shift
	local budget
	budget="$(provider_budget_secs "${deadline_mono}")"
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_file}" "${err_file}" -- "$@"
}

emit_provider_report() {
	local out_file="$1"
	local id="$2"
	local status="$3"
	local version_json="$4"
	local scope_val="$5"
	local exhaustive="$6"
	local supported_scopes_json="$7"
	local supports_retained="$8"
	local found="$9"
	local diags_json="${10}"

	jq -cn \
		--arg id "${id}" \
		--arg status "${status}" \
		--argjson version "${version_json}" \
		--arg scope "${scope_val}" \
		--argjson exhaustive "${exhaustive}" \
		--argjson supported_scopes "${supported_scopes_json}" \
		--argjson supports_retained "${supports_retained}" \
		--argjson found "${found}" \
		--argjson diags "${diags_json}" \
		'{
			id: $id,
			status: $status,
			version: $version,
			scope: $scope,
			exhaustive: $exhaustive,
			capabilities: {
				supported_scopes: $supported_scopes,
				supports_retained: $supports_retained,
				executable_found: $found,
				implemented: true
			},
			diagnostics: $diags
		}' >>"${out_file}"
}

probe_provider_capabilities() {
	local id="$1"
	local bin_name="$2"
	local is_selected="$3"
	local sanitized_path="$4"
	local supported_scopes_json="$5"
	local supports_retained="$6"
	local selected_status="${7:-ok}"
	local selected_diags="${8:-[]}"

	local found="false"
	resolve_trusted_bin "${bin_name}" "${sanitized_path}" >/dev/null 2>&1 && found="true"

	local status="not_selected"
	local diags="[]"
	if [[ ${is_selected} -eq 1 ]]; then
		status="${selected_status}"
		diags="${selected_diags}"
	fi

	jq -cn \
		--arg id "${id}" \
		--arg status "${status}" \
		--argjson supported_scopes "${supported_scopes_json}" \
		--argjson supports_retained "${supports_retained}" \
		--argjson found "${found}" \
		--argjson diags "${diags}" \
		'{
			id: $id,
			status: $status,
			version: null,
			scope: "none",
			exhaustive: false,
			capabilities: {
				supported_scopes: $supported_scopes,
				supports_retained: $supports_retained,
				executable_found: $found,
				implemented: true
			},
			diagnostics: $diags
		}'
}

# Sets PROBED_VER_JSON; emits timeout/unsupported report and returns 1 on failure (when require_zero=1).
probe_provider_version() {
	local id="$1"
	local bin_path="$2"
	local deadline_mono="$3"
	local out_tmp="$4"
	local err_tmp="$5"
	local providers_file="$6"
	local supported_scopes_json="$7"
	local supports_retained="$8"
	local require_zero="${9:-1}"

	PROBED_VER_JSON="null"
	run_provider_cmd "${deadline_mono}" "${out_tmp}" "${err_tmp}" -- "${bin_path}" --version

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		local diag_json=""
		diag_json="$(jq -cn --arg p "${id}" '[{code:"deadline_exceeded",message:"Timed out probing \($p) version.",provider:$p}]')"
		emit_provider_report "${providers_file}" "${id}" "timeout" "null" "none" "false" \
			"${supported_scopes_json}" "${supports_retained}" "true" "${diag_json}"
		return 1
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
		if [[ ${require_zero} -eq 1 ]]; then
			local diag_json=""
			diag_json="$(jq -cn --arg p "${id}" '[{code:"unsupported_version",message:"Failed to probe \($p) version noninteractively.",provider:$p}]')"
			emit_provider_report "${providers_file}" "${id}" "unsupported" "null" "none" "false" \
				"${supported_scopes_json}" "${supports_retained}" "true" "${diag_json}"
			return 1
		fi
		return 0
	fi

	local raw_ver="" clean_ver=""
	IFS= read -r raw_ver <"${out_tmp}" || true
	clean_ver="$(sanitize_display_str "${raw_ver}")"
	clean_ver="${clean_ver:0:64}"
	[[ -n ${clean_ver} ]] && PROBED_VER_JSON="$(jq -cn --arg v "${clean_ver}" '$v')"
	return 0
}

append_provider_diag() {
	local diags_file="$1"
	local code="$2"
	local msg="$3"
	jq -cn --arg c "${code}" --arg m "${msg}" --arg p "${PROV_ID}" \
		'{code: $c, message: $m, provider: $p}' >>"${diags_file}"
}

run_provider_collection() {
	local scope="$1"
	local include_finished="$2"
	local deadline_mono="$3"
	local out_tmp="$4"
	local err_tmp="$5"
	local providers_file="$6"
	local obs_file="$7"
	local diags_file="$8"

	local rows_tmp kept_tmp
	rows_tmp="$(make_temp_file)"
	kept_tmp="$(make_temp_file)"

	local -a QUERY_ROOTS=()
	init_query_roots "${scope}"

	local had_ok=0 had_partial="${PROV_INIT_PARTIAL}" had_error=0 had_timeout=0 excluded_unscoped=0 total_rows=0
	local root=""
	for root in "${QUERY_ROOTS[@]}"; do
		local budget
		budget="$(provider_budget_secs "${deadline_mono}")"
		if [[ ${budget} -le 0 ]]; then
			had_timeout=1
			append_provider_diag "${diags_file}" "deadline_exceeded" "Collector budget exhausted querying ${PROV_ID}."
			break
		fi

		"${PROV_BUILD_CMD_FN}" "${root}"
		run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
			"${out_tmp}" "${err_tmp}" -- "${PROV_CMD[@]}"

		if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
			had_timeout=1
			append_provider_diag "${diags_file}" "deadline_exceeded" "Timed out waiting for ${PROV_ID} output."
			continue
		fi
		if [[ ${RUNNER_STDOUT_TRUNCATED} -eq 1 ]]; then
			had_partial=1
			append_provider_diag "${diags_file}" "output_limit" "${PROV_ID} stdout exceeded 5 MiB cap; output truncated."
			continue
		fi
		if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
			had_error=1
			local err_code="execution_error"
			[[ ${PROV_FAIL_STATUS} == "unavailable" ]] && err_code="runtime_unavailable"
			append_provider_diag "${diags_file}" "${err_code}" "${PROV_UNAVAILABLE_MSG}"
			continue
		fi

		if ! jq -j --arg inc "${include_finished}" "${PROV_UNWRAP_JQ}" "${out_tmp}" >"${rows_tmp}" 2>/dev/null; then
			had_error=1
			append_provider_diag "${diags_file}" "invalid_response" "${PROV_ID} returned malformed or incompatible JSON."
			continue
		fi

		had_ok=1
		local observed_at
		observed_at="$(utc_now_rfc3339)"
		: >"${kept_tmp}"

		local action="" row_cwd="" row_branch="" row_loaded="" row_json=""
		while IFS= read -r -d '' action &&
			IFS= read -r -d '' row_cwd &&
			IFS= read -r -d '' row_branch &&
			IFS= read -r -d '' row_loaded &&
			IFS= read -r -d '' row_json; do
			case "${action}" in
			malformed)
				had_partial=1
				append_provider_diag "${diags_file}" "invalid_response" "Skipped malformed non-object record from ${PROV_ID}."
				continue
				;;
			remote)
				had_partial=1
				append_provider_diag "${diags_file}" "unverified_host_scope" "Skipped remote-host observation from ${PROV_ID}."
				continue
				;;
			keep) ;;
			*) continue ;;
			esac

			if [[ ${total_rows} -ge ${AGENT_STATUS_MAX_RECORDS} ]]; then
				had_partial=1
				append_provider_diag "${diags_file}" "output_limit" "Record cap reached for ${PROV_ID}."
				break 2
			fi

			classify_session_workspace "${row_cwd}" "${row_branch}"
			if [[ ${WS_AUTHORIZED} -ne 1 ]]; then
				excluded_unscoped=$((excluded_unscoped + 1))
				continue
			fi

			printf '{"row":%s,"ws":%s,"loaded":%s}\n' "${row_json}" "${WS_JSON}" "${row_loaded}" >>"${kept_tmp}"
			total_rows=$((total_rows + 1))
		done <"${rows_tmp}"

		if [[ -s ${kept_tmp} ]]; then
			jq -c \
				--arg observed_at "${observed_at}" \
				--arg namespace "${PROV_NAMESPACE}" \
				--argjson extra "${PROV_EXTRA_JSON}" \
				"${AGENT_STATUS_JQ_HELPERS}
				.ws as \$ws | .row as \$row | .loaded as \$is_loaded |
				${PROV_NORM_JQ}" "${kept_tmp}" >>"${obs_file}"
		fi
	done

	if [[ ${excluded_unscoped} -gt 0 ]]; then
		had_partial=1
		append_provider_diag "${diags_file}" "scope_unresolved" "Excluded ${excluded_unscoped} out-of-scope ${PROV_EXCLUDED_NOUN}."
	fi

	local final_status="ok"
	if [[ ${had_ok} -eq 1 ]]; then
		if [[ ${had_partial} -eq 1 || ${had_error} -eq 1 || ${had_timeout} -eq 1 ]]; then
			final_status="partial"
		fi
	elif [[ ${had_timeout} -eq 1 ]]; then
		final_status="timeout"
	else
		final_status="${PROV_FAIL_STATUS}"
	fi

	local scope_field="${PROV_SCOPE_FIELD}"
	[[ ${final_status} != "ok" && ${final_status} != "partial" ]] && scope_field="none"

	local final_exhaustive="false"
	[[ ${PROV_EXHAUSTIVE} == "true" && ${final_status} == "ok" ]] && final_exhaustive="true"

	local diags_json="[]"
	if [[ -s ${diags_file} ]]; then
		diags_json="$(jq -s 'unique_by(.code + ":" + .message)' "${diags_file}")"
	fi

	emit_provider_report "${providers_file}" "${PROV_ID}" "${final_status}" "${PROV_VER_JSON}" "${scope_field}" \
		"${final_exhaustive}" "${PROV_SCOPES_JSON}" "${PROV_SUPPORTS_RETAINED}" "true" "${diags_json}"
}
