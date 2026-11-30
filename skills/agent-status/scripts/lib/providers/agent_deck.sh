# shellcheck shell=bash
# Agent Deck local profile provider adapter (agent-deck - P1).
# shellcheck disable=SC2034,SC2153,SC2310

readonly AGENT_DECK_SCOPES_JSON='["all-local"]'

provider_agent_deck_capabilities() {
	probe_provider_capabilities "agent-deck" "agent-deck" "$1" "$2" "${AGENT_DECK_SCOPES_JSON}" "false"
}

DECK_BIN=""
DECK_USE_CACHED=0
DECK_FILTER_FLAG=""

deck_build_cmd() {
	local root="$1"
	PROV_CMD=("${DECK_BIN}" "list" "--json" "--no-archived")
	[[ ${DECK_USE_CACHED} -eq 1 ]] && PROV_CMD=("${DECK_BIN}" "list" "--cached" "--json" "--no-archived")
	[[ -n ${root} && -n ${DECK_FILTER_FLAG} ]] && PROV_CMD+=("${DECK_FILTER_FLAG}" "${root}")
	return 0
}

read -r -d '' DECK_UNWRAP_JQ <<'EOF' || true
(
	if type == "array" then .[]
	elif (type == "object" and (.sessions | type == "array")) then .sessions[]
	else error("unexpected root type")
	end
) |
if type != "object" then
	"malformed\u0000\u0000\u0000false\u0000{}\u0000"
elif .archived == true then
	empty
elif ($inc != "true" and ((.status // "") | tostring | ascii_downcase | (. == "stopped" or . == "exited"))) then
	empty
else
	(if (.cwd | type) == "string" then .cwd elif (.path | type) == "string" then .path else "" end) as $cwd |
	(if (.branch | type) == "string" then .branch else "" end) as $br |
	"keep\u0000\($cwd)\u0000\($br)\u0000false\u0000" + tojson + "\u0000"
end
EOF

read -r -d '' DECK_NORM_JQ <<'EOF' || true
$extra.stale_threshold as $stale_threshold |
(clean_nonempty($row.id)) as $deck_id |
(clean_nonempty($row.nativeSessionId // $row.sessionId)) as $native_sid |
((clean_nonempty($row.agent // $row.tool) // "unknown") | ascii_downcase) as $agent_raw |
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

(to_rfc3339_any($row.observedAt // $row.updatedAt)) as $row_ts |
(($observed_at | fromdateiso8601)) as $now_ep |
(if $row_ts != null then (try ($row_ts | fromdateiso8601) catch null) else null end) as $obs_ep |
((clean_nonempty($row.statusSource // $row.status_source) // "unknown") | ascii_downcase) as $source |

(
	if $obs_ep == null then "unknown"
	elif ($now_ep - $obs_ep) > $stale_threshold then "stale"
	else "current"
	end
) as $freshness |

((clean_nonempty($row.status) // "unknown") | ascii_downcase) as $st |
(clean_nonempty($row.substate)) as $sub |
((clean_nonempty($row.waitingFor)) | if . != null then ascii_downcase else null end) as $wf |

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

([
	(if $freshness == "stale" then {code: "stale_observation", message: "Agent Deck observation timestamp is older than 30 seconds.", provider: "agent-deck"} else empty end),
	(if $sess_status == "unknown" then {code: "unknown_native_state", message: "Unrecognized Agent Deck state mapped to unknown.", provider: "agent-deck"} else empty end)
]) as $row_diags |

([
	{provider: "agent-deck", dimension: "session_status", field: "status", value: $st, freshness: $freshness, confidence: (if $source == "hook" then "high" else "medium" end), observed_at: ($row_ts // $observed_at)},
	(if $proc_status != "unknown" then {provider: "agent-deck", dimension: "process_status", field: "status", value: $proc_status, freshness: $freshness, confidence: "medium", observed_at: ($row_ts // $observed_at)} else empty end),
	(if $exec_outcome != "unknown" then {provider: "agent-deck", dimension: "execution_outcome", field: "status", value: $exec_outcome, freshness: $freshness, confidence: "medium", observed_at: ($row_ts // $observed_at)} else empty end)
]) as $ev |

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
	started_at: (to_rfc3339_any($row.startedAt)),
	observed_at: ($row_ts // $observed_at),
	last_activity_at: null,
	evidence: $ev,
	diagnostics: $row_diags
}
EOF

provider_agent_deck_observe() {
	local is_selected="$1"
	local scope="$2"
	local include_finished="$3"
	local deadline_mono="$4"
	local sanitized_path="$5"
	local providers_file="$6"
	local obs_file="$7"

	if [[ ${is_selected} -eq 0 ]]; then
		emit_provider_report "${providers_file}" "agent-deck" "not_selected" "null" "none" "false" "${AGENT_DECK_SCOPES_JSON}" "false" "false" "[]"
		return 0
	fi

	if [[ ${AGENT_STATUS_ALLOW_PANE_DERIVED:-1} == "0" ]]; then
		emit_provider_report "${providers_file}" "agent-deck" "not_authorized" "null" "none" "false" "${AGENT_DECK_SCOPES_JSON}" "false" "false" \
			'[{"code":"not_authorized","message":"Pane-derived Agent Deck observation disabled by policy.","provider":"agent-deck"}]'
		return 0
	fi

	local deck_bin=""
	if ! deck_bin="$(resolve_trusted_bin "agent-deck" "${sanitized_path}")"; then
		emit_provider_report "${providers_file}" "agent-deck" "not_installed" "null" "none" "false" "${AGENT_DECK_SCOPES_JSON}" "false" "false" \
			'[{"code":"runtime_unavailable","message":"Trusted agent-deck executable not found on PATH.","provider":"agent-deck"}]'
		return 0
	fi

	local out_tmp err_tmp diags_file
	out_tmp="$(make_temp_file)"
	err_tmp="$(make_temp_file)"
	diags_file="$(make_temp_file)"

	probe_provider_version "agent-deck" "${deck_bin}" "${deadline_mono}" "${out_tmp}" "${err_tmp}" \
		"${providers_file}" "${AGENT_DECK_SCOPES_JSON}" "false" 1 || return 0
	local ver_json="${PROBED_VER_JSON}"

	run_provider_cmd "${deadline_mono}" "${out_tmp}" "${err_tmp}" -- "${deck_bin}" list --help

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_provider_report "${providers_file}" "agent-deck" "timeout" "${ver_json}" "none" "false" "${AGENT_DECK_SCOPES_JSON}" "false" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing agent-deck list help.","provider":"agent-deck"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]] || ! help_has_flag "${out_tmp}" "--json"; then
		emit_provider_report "${providers_file}" "agent-deck" "unsupported" "${ver_json}" "none" "false" "${AGENT_DECK_SCOPES_JSON}" "false" "true" \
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
			emit_provider_report "${providers_file}" "agent-deck" "not_authorized" "${ver_json}" "none" "false" "${AGENT_DECK_SCOPES_JSON}" "false" "true" \
				'[{"code":"scope_unresolved","message":"agent-deck list lacks a verified repository/workspace filter; use --scope all-local.","provider":"agent-deck"}]'
			return 0
		fi
	fi

	reset_provider_ctx
	PROV_ID="agent-deck"
	PROV_SCOPES_JSON="${AGENT_DECK_SCOPES_JSON}"
	PROV_SUPPORTS_RETAINED="false"
	PROV_SCOPE_FIELD="${scope}"
	[[ ${scope} == "all-local" ]] && PROV_SCOPE_FIELD="all_local"
	PROV_FAIL_STATUS="error"
	PROV_EXHAUSTIVE="false"
	PROV_VER_JSON="${ver_json}"
	PROV_EXCLUDED_NOUN="Agent Deck session(s)"
	PROV_NAMESPACE="agent-deck-local"
	PROV_UNAVAILABLE_MSG="agent-deck list exited with an error."

	DECK_BIN="${deck_bin}"
	DECK_FILTER_FLAG="${filter_flag}"
	DECK_USE_CACHED=0
	if [[ ${AGENT_STATUS_AGENT_DECK_CACHED:-0} == "1" ]] && help_has_flag "${out_tmp}" "--cached"; then
		DECK_USE_CACHED=1
	fi

	PROV_EXTRA_JSON="{\"stale_threshold\":${AGENT_STATUS_STALE_THRESHOLD_SECS}}"
	PROV_BUILD_CMD_FN="deck_build_cmd"
	PROV_UNWRAP_JQ="${DECK_UNWRAP_JQ}"
	PROV_NORM_JQ="${DECK_NORM_JQ}"

	run_provider_collection "${scope}" "${include_finished}" "${deadline_mono}" \
		"${out_tmp}" "${err_tmp}" "${providers_file}" "${obs_file}" "${diags_file}"
}
