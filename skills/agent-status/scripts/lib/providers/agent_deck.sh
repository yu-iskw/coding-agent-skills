# shellcheck shell=bash
# Agent Deck local profile provider adapter (agent-deck - P1).
# shellcheck disable=SC2310

provider_agent_deck_capabilities() {
	local is_selected="$1"
	local sanitized_path="$2"

	local found="false"
	if resolve_trusted_bin "agent-deck" "${sanitized_path}" >/dev/null 2>&1; then
		found="true"
	fi

	local status="not_selected"
	[[ ${is_selected} -eq 1 ]] && status="ok"

	jq -cn \
		--arg status "${status}" \
		--argjson found "${found}" \
		'{
			id: "agent-deck",
			status: $status,
			version: null,
			scope: "none",
			exhaustive: false,
			capabilities: {
				supported_scopes: ["all-local"],
				supports_retained: false,
				executable_found: $found,
				implemented: true
			},
			diagnostics: []
		}'
}

emit_agent_deck_provider_report() {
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
			id: "agent-deck",
			status: $status,
			version: $version,
			scope: $scope,
			exhaustive: $exhaustive,
			capabilities: {
				supported_scopes: ["all-local"],
				supports_retained: false,
				executable_found: $found,
				implemented: true
			},
			diagnostics: $diags
		}' >>"${providers_file}"
}

normalize_agent_deck_row() {
	local row_json="$1"
	local ws_json="$2"
	local observed_at="$3"
	local stale_threshold="$4"

	jq -cn \
		--argjson row "${row_json}" \
		--argjson ws "${ws_json}" \
		--arg observed_at "${observed_at}" \
		--argjson stale_threshold "${stale_threshold}" '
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

		(clean_nonempty($row.id // null)) as $deck_id |
		(clean_nonempty($row.nativeSessionId // $row.sessionId // null)) as $native_sid |
		((clean_nonempty($row.agent // $row.tool // null) // "unknown") | ascii_downcase) as $agent_raw |
		(if $agent_raw == "claude" then "claude-code" else $agent_raw end) as $agent_name |
		(if $agent_name == "claude-code" then "claude-native" elif $agent_name == "codex" then "codex-native" else "agent-deck" end) as $native_prov |

		([
			(if $deck_id != null then {provider: "agent-deck", id: $deck_id, kind: "short_id", namespace: "agent-deck-local"} else empty end),
			(if $native_sid != null then {provider: $native_prov, id: $native_sid, kind: "session_id", namespace: "current-config"} else empty end)
		]) as $identities |

		(if $deck_id != null then "agent-deck:\($deck_id)"
		 elif $native_sid != null then "\($native_prov):\($native_sid)"
		 else null end) as $canon_id |

		(($identities | length) > 0) as $selectable |
		(if $selectable then $identities else [{provider: "agent-deck", id: "unselectable", kind: "unselectable", namespace: "agent-deck-local"}] end) as $final_identities |

		(to_rfc3339_any($row.observedAt // $row.updatedAt // null)) as $row_ts |
		(($observed_at | fromdateiso8601)) as $now_ep |
		(if $row_ts != null then (try ($row_ts | fromdateiso8601) catch null) else null end) as $obs_ep |
		((clean_nonempty($row.statusSource // $row.status_source // null) // "unknown") | ascii_downcase) as $source |

		(
			if $obs_ep == null then "unknown"
			elif ($now_ep - $obs_ep) > $stale_threshold then "stale"
			else "current"
			end
		) as $freshness |

		((clean_nonempty($row.status // null) // "unknown") | ascii_downcase) as $st |
		((clean_nonempty($row.substate // null)) | if . != null then ascii_downcase else null end) as $sub |
		((clean_nonempty($row.waitingFor // null)) | if . != null then ascii_downcase else null end) as $wf |

		(
			if $st == "running" or $st == "busy" or $st == "active" then "running"
			elif $st == "idle" then "idle"
			elif $st == "waiting" then
				if $wf == "permission prompt" or $wf == "permission_prompt" or $wf == "sandbox request" then "waiting_for_approval"
				elif $wf == "input needed" or $wf == "input_needed" then "waiting_for_input"
				else "blocked"
				end
			elif $st == "blocked" then "blocked"
			elif $st == "stopped" or $st == "exited" then "stopped"
			elif $st == "error" or $st == "failed" then "error"
			else "unknown"
			end
		) as $sess_status |

		(
			if $st == "stopped" or $st == "exited" then "exited"
			elif $st == "running" or $st == "busy" or $st == "active" or $st == "idle" or $st == "waiting" or $st == "blocked" then "alive"
			else "unknown"
			end
		) as $proc_status |

		(
			if $wf == "permission prompt" or $wf == "permission_prompt" then "permission_prompt"
			elif $wf == "sandbox request" or $wf == "sandbox_request" then "sandbox_request"
			elif $wf == "input needed" or $wf == "input_needed" then "input_needed"
			elif $st == "waiting" or $st == "blocked" then (if $sub != null then "other" else null end)
			else null end
		) as $wait_reason |

		(if $st == "error" or $st == "failed" then "failed" else "unknown" end) as $exec_outcome |

		(
			[
				(if $freshness == "stale" then {code: "stale_observation", message: "Agent Deck observation timestamp is older than 30 seconds.", provider: "agent-deck"} else empty end),
				(if $sess_status == "unknown" then {code: "unknown_native_state", message: "Unrecognized Agent Deck state mapped to unknown.", provider: "agent-deck"} else empty end)
			]
		) as $row_diags |

		(
			[
				{provider: "agent-deck", dimension: "session_status", field: "status", value: $st, freshness: $freshness, confidence: (if $source == "hook" then "high" else "medium" end), observed_at: ($row_ts // $observed_at)},
				(if $proc_status != "unknown" then {provider: "agent-deck", dimension: "process_status", field: "status", value: $proc_status, freshness: $freshness, confidence: "medium", observed_at: ($row_ts // $observed_at)} else empty end),
				(if $exec_outcome != "unknown" then {provider: "agent-deck", dimension: "execution_outcome", field: "status", value: $exec_outcome, freshness: $freshness, confidence: "medium", observed_at: ($row_ts // $observed_at)} else empty end)
			]
		) as $ev |

		{
			id: $canon_id,
			selectable: $selectable,
			agent: $agent_name,
			identities: $final_identities,
			execution_host: {kind: "local", id: null},
			workspace: {
				relationship: $ws.relationship,
				relative_path: $ws.relative_path,
				branch: $ws.branch
			},
			session_status: $sess_status,
			process_status: $proc_status,
			execution: {id: null, outcome: $exec_outcome},
			task: {id: null, status: "unknown"},
			deliverable_status: "unknown",
			waiting_reason: $wait_reason,
			started_at: (to_rfc3339_any($row.startedAt // null)),
			observed_at: ($row_ts // $observed_at),
			last_activity_at: null,
			evidence: $ev,
			diagnostics: $row_diags
		}
	'
}

provider_agent_deck_observe() {
	local is_selected="$1"
	local scope="$2"
	local include_finished="$3"
	local deadline_mono="$4"
	local sanitized_path="$5"
	local providers_file="$6"
	local obs_file="$7"

	if [[ ${is_selected} -eq 0 ]]; then
		emit_agent_deck_provider_report "${providers_file}" "not_selected" "null" "none" "false" "false" "[]"
		return 0
	fi

	if [[ ${AGENT_STATUS_ALLOW_PANE_DERIVED:-1} == "0" ]]; then
		emit_agent_deck_provider_report "${providers_file}" "not_authorized" "null" "none" "false" "false" \
			'[{"code":"not_authorized","message":"Pane-derived Agent Deck observation disabled by policy.","provider":"agent-deck"}]'
		return 0
	fi

	local deck_bin=""
	if ! deck_bin="$(resolve_trusted_bin "agent-deck" "${sanitized_path}")"; then
		emit_agent_deck_provider_report "${providers_file}" "not_installed" "null" "none" "false" "false" \
			'[{"code":"runtime_unavailable","message":"Trusted agent-deck executable not found on PATH.","provider":"agent-deck"}]'
		return 0
	fi

	local out_tmp err_tmp budget
	out_tmp="$(make_temp_file)"
	err_tmp="$(make_temp_file)"

	budget="$(provider_budget_secs "${deadline_mono}")"
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_tmp}" "${err_tmp}" -- "${deck_bin}" --version

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_agent_deck_provider_report "${providers_file}" "timeout" "null" "none" "false" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing agent-deck version.","provider":"agent-deck"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
		emit_agent_deck_provider_report "${providers_file}" "unsupported" "null" "none" "false" "true" \
			'[{"code":"unsupported_version","message":"Failed to probe agent-deck version noninteractively.","provider":"agent-deck"}]'
		return 0
	fi

	local raw_ver="" clean_ver="" ver_json="null"
	IFS= read -r raw_ver <"${out_tmp}" || true
	clean_ver="$(sanitize_display_str "${raw_ver}")"
	clean_ver="${clean_ver:0:64}"
	[[ -n ${clean_ver} ]] && ver_json="$(jq -cn --arg v "${clean_ver}" '$v')"

	budget="$(provider_budget_secs "${deadline_mono}")"
	run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
		"${out_tmp}" "${err_tmp}" -- "${deck_bin}" list --help

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_agent_deck_provider_report "${providers_file}" "timeout" "${ver_json}" "none" "false" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing agent-deck list help.","provider":"agent-deck"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]] || ! help_has_flag "${out_tmp}" "--json"; then
		emit_agent_deck_provider_report "${providers_file}" "unsupported" "${ver_json}" "none" "false" "true" \
			'[{"code":"unsupported_version","message":"Installed agent-deck CLI does not support list --json.","provider":"agent-deck"}]'
		return 0
	fi

	local filter_flag=""
	if [[ ${scope} == "repo" || ${scope} == "workspace" ]]; then
		if help_has_flag "${out_tmp}" "--cwd"; then
			filter_flag="--cwd"
		elif help_has_flag "${out_tmp}" "--repo"; then
			filter_flag="--repo"
		else
			emit_agent_deck_provider_report "${providers_file}" "not_authorized" "${ver_json}" "none" "false" "true" \
				'[{"code":"scope_unresolved","message":"agent-deck list lacks a verified repository/workspace filter; use --scope all-local.","provider":"agent-deck"}]'
			return 0
		fi
	fi

	local use_cached=0
	if [[ ${AGENT_STATUS_AGENT_DECK_CACHED:-0} == "1" ]] && help_has_flag "${out_tmp}" "--cached"; then
		use_cached=1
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
			diags_arr+=('{"code":"deadline_exceeded","message":"Collector budget exhausted querying agent-deck.","provider":"agent-deck"}')
			break
		fi

		local -a cmd=("${deck_bin}" "list" "--json" "--no-archived")
		[[ ${use_cached} -eq 1 ]] && cmd=("${deck_bin}" "list" "--cached" "--json" "--no-archived")
		[[ -n ${root} && -n ${filter_flag} ]] && cmd+=("${filter_flag}" "${root}")

		run_bounded_cmd "${budget}" "${AGENT_STATUS_MAX_STDOUT_BYTES}" "${AGENT_STATUS_MAX_STDERR_BYTES}" \
			"${out_tmp}" "${err_tmp}" -- "${cmd[@]}"

		if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
			had_timeout=1
			diags_arr+=('{"code":"deadline_exceeded","message":"Timed out waiting for agent-deck list output.","provider":"agent-deck"}')
			continue
		fi
		if [[ ${RUNNER_STDOUT_TRUNCATED} -eq 1 ]]; then
			had_partial=1
			diags_arr+=('{"code":"output_limit","message":"agent-deck stdout exceeded 5 MiB cap.","provider":"agent-deck"}')
			continue
		fi
		if [[ ${RUNNER_EXIT_CODE} -ne 0 ]]; then
			had_error=1
			diags_arr+=('{"code":"execution_error","message":"agent-deck list exited with an error.","provider":"agent-deck"}')
			continue
		fi

		local rows_tmp
		rows_tmp="$(make_temp_file)"
		if ! jq -c '
			if type == "array" then .[]
			elif (type == "object" and (.sessions | type == "array")) then .sessions[]
			else error("unexpected root type")
			end
		' "${out_tmp}" >"${rows_tmp}" 2>/dev/null; then
			had_error=1
			diags_arr+=('{"code":"invalid_response","message":"agent-deck returned malformed JSON.","provider":"agent-deck"}')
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
			if jq -e '.archived == true' <<<"${row_json}" >/dev/null 2>&1; then
				continue
			fi
			if [[ ${include_finished} != "true" ]] && jq -e '(.status == "stopped" or .status == "exited")' <<<"${row_json}" >/dev/null 2>&1; then
				continue
			fi
			if [[ ${total_rows} -ge ${AGENT_STATUS_MAX_RECORDS} ]]; then
				had_partial=1
				diags_arr+=('{"code":"output_limit","message":"Record cap reached for agent-deck.","provider":"agent-deck"}')
				break 2
			fi

			local row_cwd="" row_branch="" ws_json="" auth=""
			row_cwd="$(jq -r 'if (.cwd | type) == "string" then .cwd elif (.path | type) == "string" then .path else "" end' <<<"${row_json}")"
			row_branch="$(jq -r 'if (.branch | type) == "string" then .branch else "" end' <<<"${row_json}")"
			ws_json="$(classify_session_workspace "${row_cwd}" "${row_branch}")"
			auth="$(jq -r '.authorized' <<<"${ws_json}")"
			if [[ ${auth} != "true" ]]; then
				excluded_unscoped=$((excluded_unscoped + 1))
				continue
			fi

			normalize_agent_deck_row "${row_json}" "${ws_json}" "${observed_at}" "${AGENT_STATUS_STALE_THRESHOLD_SECS}" >>"${obs_file}"
			total_rows=$((total_rows + 1))
		done <"${rows_tmp}"
	done

	if [[ ${excluded_unscoped} -gt 0 ]]; then
		had_partial=1
		diags_arr+=("$(jq -cn --argjson n "${excluded_unscoped}" '{code:"scope_unresolved",message:("Excluded \($n) out-of-scope Agent Deck session(s)."),provider:"agent-deck"}')")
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

	emit_agent_deck_provider_report "${providers_file}" "${final_status}" "${ver_json}" "${scope_field}" "false" "true" "${diags_json}"
}
