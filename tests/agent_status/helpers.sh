# shellcheck shell=bash
# Shared test helpers, assertions, JSON Schema structural validator, and git/fake-CLI builders.
# shellcheck disable=SC2034

TEST_PASS=0
TEST_FAIL=0
TEST_ROOT_DIR="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT_DIR="$(cd -P -- "${TEST_ROOT_DIR}/../.." && pwd -P)"
AGENT_STATUS_BIN="${REPO_ROOT_DIR}/skills/agent-status/scripts/agent_status.sh"
FIXTURES_DIR="${TEST_ROOT_DIR}/fixtures"

declare -a TEST_TMP_DIRS=()

cleanup_test_tmps() {
	local d
	for d in "${TEST_TMP_DIRS[@]}"; do
		if [[ -n ${d} && -d ${d} ]]; then
			rm -rf -- "${d}"
		fi
	done
}

make_test_dir() {
	local d
	d="$(mktemp -d)"
	TEST_TMP_DIRS+=("${d}")
	printf '%s' "${d}"
}

pass_test() {
	local name="$1"
	TEST_PASS=$((TEST_PASS + 1))
	printf '  PASS: %s\n' "${name}"
}

fail_test() {
	local name="$1"
	local detail="${2:-}"
	TEST_FAIL=$((TEST_FAIL + 1))
	printf '  FAIL: %s (%s)\n' "${name}" "${detail}" >&2
}

assert_eq() {
	local actual="$1"
	local expected="$2"
	local msg="$3"
	if [[ ${actual} == "${expected}" ]]; then
		pass_test "${msg}"
	else
		fail_test "${msg}" "expected='${expected}' actual='${actual}'"
	fi
}

assert_contains() {
	local haystack="$1"
	local needle="$2"
	local msg="$3"
	if [[ ${haystack} == *"${needle}"* ]]; then
		pass_test "${msg}"
	else
		fail_test "${msg}" "missing substring '${needle}'"
	fi
}

assert_not_contains() {
	local haystack="$1"
	local needle="$2"
	local msg="$3"
	if [[ ${haystack} != *"${needle}"* ]]; then
		pass_test "${msg}"
	else
		fail_test "${msg}" "unexpected substring '${needle}'"
	fi
}

assert_jq() {
	local json_str="$1"
	local expr="$2"
	local msg="$3"
	if jq -e "${expr}" <<<"${json_str}" >/dev/null 2>&1; then
		pass_test "${msg}"
	else
		fail_test "${msg}" "jq check failed: ${expr}"
	fi
}

# Validate JSON against AgentStatusEnvelopeV1 (skills/agent-status/assets/status-v1.schema.json)
validate_envelope_schema() {
	local json_str="$1"
	local msg="${2:-envelope matches status-v1.schema.json}"
	if jq -e '
		def is_dt: (type == "string") and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$");
		def valid_diag:
			(type == "object") and
			((keys | sort) == ["code", "message", "provider"]) and
			(.code | IN("scope_unresolved","provider_not_implemented","unsupported_version","runtime_unavailable","unverified_host_scope","invalid_response","unknown_native_state","stale_observation","conflicting_evidence","identity_ambiguous","session_not_observed","output_limit","deadline_exceeded","not_authorized","execution_error")) and
			((.message | type) == "string" and (.message | length) > 0) and
			(.provider == null or (.provider | type) == "string");
		def valid_prov:
			(type == "object") and
			((keys | sort) == ["capabilities", "diagnostics", "exhaustive", "id", "scope", "status", "version"]) and
			((.id | type) == "string" and (.id | length) > 0) and
			(.status | IN("ok","partial","not_installed","unsupported","not_authorized","unavailable","timeout","error","not_selected")) and
			(.version == null or (.version | type) == "string") and
			(.scope | IN("repo","workspace","current_config","all_local","none")) and
			((.exhaustive | type) == "boolean") and
			((.capabilities | type) == "object") and
			((.capabilities | keys | sort) == ["executable_found","implemented","supported_scopes","supports_retained"]) and
			((.capabilities.supported_scopes | type) == "array" and all(.capabilities.supported_scopes[]; IN("repo","workspace","all-local"))) and
			((.capabilities.supports_retained | type) == "boolean") and
			((.capabilities.executable_found | type) == "boolean") and
			((.capabilities.implemented | type) == "boolean") and
			((.diagnostics | type) == "array" and all(.diagnostics[]; valid_diag));
		def valid_ident:
			(type == "object") and
			((keys | sort) == ["id","kind","namespace","provider"]) and
			((.provider | type) == "string" and (.provider | length) > 0) and
			((.id | type) == "string" and (.id | length) > 0) and
			(.kind | IN("session_id","short_id","terminal_id","thread_id","unselectable")) and
			((.namespace | type) == "string" and (.namespace | length) > 0);
		def valid_ev:
			(type == "object") and
			((keys | sort) == ["confidence","dimension","field","freshness","observed_at","provider","value"]) and
			((.provider | type) == "string" and (.provider | length) > 0) and
			(.dimension | IN("session_status","process_status","execution_outcome","task_status","deliverable_status")) and
			((.field | type) == "string" and (.field | length) > 0) and
			((.value | type) == "string" and (.value | length) > 0) and
			(.freshness | IN("current","stale","unknown")) and
			(.confidence | IN("high","medium","low","unknown")) and
			(.observed_at | is_dt);
		def valid_sess:
			(type == "object") and
			((keys | sort) == ["agent","deliverable_status","diagnostics","evidence","execution","execution_host","id","identities","last_activity_at","observed_at","process_status","selectable","session_status","started_at","task","waiting_reason","workspace"]) and
			(.id == null or (.id | type) == "string") and
			((.selectable | type) == "boolean") and
			((.agent | type) == "string" and (.agent | length) > 0) and
			((.identities | type) == "array" and all(.identities[]; valid_ident)) and
			((.execution_host | keys | sort) == ["id","kind"]) and
			(.execution_host.kind | IN("local","container","wsl","remote","unknown")) and
			(.execution_host.id == null or (.execution_host.id | type) == "string") and
			((.workspace | keys | sort) == ["branch","relationship","relative_path"]) and
			(.workspace.relationship | IN("checkout_root","linked_worktree","subdirectory","workspace_root","all_local","unknown")) and
			(.workspace.relative_path == null or (.workspace.relative_path | type) == "string") and
			(.workspace.branch == null or (.workspace.branch | type) == "string") and
			(.session_status | IN("running","idle","waiting_for_approval","waiting_for_input","blocked","stopped","error","unknown")) and
			(.process_status | IN("alive","exited","unknown")) and
			((.execution | keys | sort) == ["id","outcome"]) and
			(.execution.id == null or (.execution.id | type) == "string") and
			(.execution.outcome | IN("pending","in_progress","succeeded","failed","cancelled","unknown")) and
			((.task | keys | sort) == ["id","status"]) and
			(.task.id == null or (.task.id | type) == "string") and
			(.task.status | IN("pending","in_progress","succeeded","failed","cancelled","unknown")) and
			(.deliverable_status | IN("verified","not_verified","unknown")) and
			(.waiting_reason == null or (.waiting_reason | IN("permission_prompt","sandbox_request","input_needed","worker_request","dialog_open","other"))) and
			(.started_at == null or (.started_at | is_dt)) and
			(.observed_at | is_dt) and
			(.last_activity_at == null or (.last_activity_at | is_dt)) and
			((.evidence | type) == "array" and all(.evidence[]; valid_ev)) and
			((.diagnostics | type) == "array" and all(.diagnostics[]; valid_diag));

		(type == "object") and
		((keys | sort) == ["coverage","diagnostics","observed_at","providers","query","schema_version","sessions","started_at"]) and
		(.schema_version == "1.0") and
		((.query | keys | sort) == ["include_finished","needs_attention","providers","scope","session"]) and
		(.query.scope | IN("repo","workspace","all-local")) and
		((.query.include_finished | type) == "boolean") and
		((.query.needs_attention | type) == "boolean") and
		((.query.providers | type) == "array" and all(.query.providers[]; (type == "string" and length > 0))) and
		(.query.session == null or (.query.session | type) == "string") and
		(.started_at | is_dt) and
		(.observed_at | is_dt) and
		(.coverage | IN("complete","partial","unavailable")) and
		((.providers | type) == "array" and all(.providers[]; valid_prov)) and
		((.sessions | type) == "array" and all(.sessions[]; valid_sess)) and
		((.diagnostics | type) == "array" and all(.diagnostics[]; valid_diag))
	' <<<"${json_str}" >/dev/null 2>&1; then
		pass_test "${msg}"
	else
		fail_test "${msg}" "JSON envelope failed schema validation"
	fi
}

make_fake_bin() {
	local bin_dir="$1"
	local name="$2"
	local script_body="${3:-}"
	mkdir -p -- "${bin_dir}"
	if [[ -n ${script_body} ]]; then
		printf '#!/usr/bin/env bash\n%s\n' "${script_body}" >"${bin_dir}/${name}"
	else
		{
			printf '#!/usr/bin/env bash\n'
			cat
		} >"${bin_dir}/${name}"
	fi
	chmod +x -- "${bin_dir}/${name}"
}

clean_test_path() {
	local bin_dir="$1"
	printf '%s:/usr/bin:/bin:/usr/local/bin' "${bin_dir}"
}

git_init_clean() {
	local dir="$1"
	git init -q -- "${dir}"
	git -C "${dir}" config user.email "test@example.com"
	git -C "${dir}" config user.name "Test User"
	printf 'seed\n' >"${dir}/README.md"
	git -C "${dir}" add README.md
	git -C "${dir}" commit -qm "init"
}
