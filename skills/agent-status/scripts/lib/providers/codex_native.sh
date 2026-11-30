# shellcheck shell=bash
# OpenAI Codex App Server scoped provider adapter (codex-native - P2).
# shellcheck disable=SC2034,SC2153,SC2310

readonly CODEX_SCOPES_JSON='["repo","workspace","all-local"]'

provider_codex_capabilities() {
	probe_provider_capabilities "codex-native" "codex" "$1" "$2" "${CODEX_SCOPES_JSON}" "true"
}

CODEX_BIN=""

codex_build_cmd() {
	local root="$1"
	PROV_CMD=("${CODEX_BIN}" "app-server" "--observe-json" "--include-turns=false")
	[[ -n ${root} ]] && PROV_CMD+=("--cwd" "${root}")
	return 0
}

read -r -d '' CODEX_UNWRAP_JQ <<'EOF' || true
((.result.data? // .data?)) as $rows |
if ($rows | type) != "array" then error("unexpected root type") else
((.result.loadedIds? // .loadedIds? // []) | if type == "array" then . else [] end) as $loaded |
$rows[] | . as $row |
if ($row | type) != "object" then
	"malformed\u0000\u0000\u0000false\u0000{}\u0000"
else
	(if ($row.cwd | type) == "string" then $row.cwd else "" end) as $cwd |
	(if ($row.gitInfo.branch? | type) == "string" then $row.gitInfo.branch else "" end) as $br |
	((($row.id | type) == "string") and ($row.id as $rid | ($loaded | index($rid)) != null)) as $is_loaded |
	"keep\u0000\($cwd)\u0000\($br)\u0000\($is_loaded | tostring)\u0000" + ($row | tojson) + "\u0000"
end
end
EOF

read -r -d '' CODEX_NORM_JQ <<'EOF' || true
(clean_nonempty($row.id)) as $tid |
(if $tid != null then [{provider: "codex-native", id: $tid, kind: "thread_id", namespace: $namespace}] else [{provider: "codex-native", id: "unselectable", kind: "unselectable", namespace: $namespace}] end) as $identities |
(if $tid != null then "codex-native:\($tid)" else null end) as $canon_id |

(clean_nonempty($row.status.type // $row.status) // "unknown") as $st |
(($row.status.activeFlags // []) | if type == "array" then . else [] end) as $flags |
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

([
	{provider: "codex-native", dimension: "session_status", field: "status.type", value: $st, freshness: "current", confidence: (if $st == "notLoaded" then "low" else "high" end), observed_at: $observed_at},
	(if $norm.proc != "unknown" then {provider: "codex-native", dimension: "process_status", field: "loaded", value: $norm.proc, freshness: "current", confidence: "high", observed_at: $observed_at} else empty end),
	(if $norm.outcome != "unknown" then {provider: "codex-native", dimension: "execution_outcome", field: "status.type", value: $norm.outcome, freshness: "current", confidence: "high", observed_at: $observed_at} else empty end)
]) as $ev |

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
	started_at: (to_rfc3339_any($row.createdAt)),
	observed_at: $observed_at,
	last_activity_at: null,
	evidence: $ev,
	diagnostics: (if ($st != "notLoaded" and $norm.sess == "unknown") then [{code: "unknown_native_state", message: "Unrecognized Codex App Server thread state mapped to unknown.", provider: "codex-native"}] else [] end)
}
EOF

provider_codex_observe() {
	local is_selected="$1"
	local scope="$2"
	local include_finished="$3"
	local deadline_mono="$4"
	local sanitized_path="$5"
	local providers_file="$6"
	local obs_file="$7"

	if [[ ${is_selected} -eq 0 ]]; then
		emit_provider_report "${providers_file}" "codex-native" "not_selected" "null" "none" "false" "${CODEX_SCOPES_JSON}" "true" "false" "[]"
		return 0
	fi

	local codex_bin=""
	if ! codex_bin="$(resolve_trusted_bin "codex" "${sanitized_path}")"; then
		emit_provider_report "${providers_file}" "codex-native" "unsupported" "null" "none" "false" "${CODEX_SCOPES_JSON}" "true" "false" \
			'[{"code":"provider_not_implemented","message":"Codex CLI not found and Codex App Server endpoint is not configured.","provider":"codex-native"}]'
		return 0
	fi

	local out_tmp err_tmp diags_file
	out_tmp="$(make_temp_file)"
	err_tmp="$(make_temp_file)"
	diags_file="$(make_temp_file)"

	probe_provider_version "codex-native" "${codex_bin}" "${deadline_mono}" "${out_tmp}" "${err_tmp}" \
		"${providers_file}" "${CODEX_SCOPES_JSON}" "true" 0 || return 0
	local ver_json="${PROBED_VER_JSON}"

	# Probe read-only app-server status capability without starting a new server.
	run_provider_cmd "${deadline_mono}" "${out_tmp}" "${err_tmp}" -- "${codex_bin}" app-server --help

	if [[ ${RUNNER_TIMED_OUT} -eq 1 ]]; then
		emit_provider_report "${providers_file}" "codex-native" "timeout" "${ver_json}" "none" "false" "${CODEX_SCOPES_JSON}" "true" "true" \
			'[{"code":"deadline_exceeded","message":"Timed out probing codex app-server help.","provider":"codex-native"}]'
		return 0
	fi
	if [[ ${RUNNER_EXIT_CODE} -ne 0 ]] || ! help_has_flag "${out_tmp}" "--observe-json"; then
		emit_provider_report "${providers_file}" "codex-native" "unsupported" "${ver_json}" "none" "false" "${CODEX_SCOPES_JSON}" "true" "true" \
			'[{"code":"provider_not_implemented","message":"Installed codex CLI lacks verified non-mutating app-server observational client.","provider":"codex-native"}]'
		return 0
	fi
	if [[ ${scope} == "repo" || ${scope} == "workspace" ]] && ! help_has_flag "${out_tmp}" "--cwd"; then
		emit_provider_report "${providers_file}" "codex-native" "unsupported" "${ver_json}" "none" "false" "${CODEX_SCOPES_JSON}" "true" "true" \
			'[{"code":"unsupported_version","message":"Codex observational client lacks --cwd scope filter.","provider":"codex-native"}]'
		return 0
	fi

	reset_provider_ctx
	PROV_ID="codex-native"
	PROV_SCOPES_JSON="${CODEX_SCOPES_JSON}"
	PROV_SUPPORTS_RETAINED="true"
	PROV_SCOPE_FIELD="${scope}"
	[[ ${scope} == "all-local" ]] && PROV_SCOPE_FIELD="all_local"
	PROV_FAIL_STATUS="unavailable"
	PROV_EXHAUSTIVE="false"
	PROV_VER_JSON="${ver_json}"
	PROV_EXCLUDED_NOUN="Codex thread(s)"
	PROV_NAMESPACE="codex-app-server-local"
	PROV_UNAVAILABLE_MSG="Codex App Server runtime is not running or returned an error."

	CODEX_BIN="${codex_bin}"
	PROV_BUILD_CMD_FN="codex_build_cmd"
	PROV_UNWRAP_JQ="${CODEX_UNWRAP_JQ}"
	PROV_NORM_JQ="${CODEX_NORM_JQ}"

	run_provider_collection "${scope}" "${include_finished}" "${deadline_mono}" \
		"${out_tmp}" "${err_tmp}" "${providers_file}" "${obs_file}" "${diags_file}"
}
