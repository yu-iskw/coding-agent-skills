#!/usr/bin/env bash
# Read-only cross-agent observability collector (Bash + jq).
# shellcheck disable=SC2310

set -Eeuo pipefail

resolve_script_dir() {
	local src="${BASH_SOURCE[0]}"
	while [[ -L ${src} ]]; do
		local dir
		dir="$(cd -P -- "$(dirname -- "${src}")" && pwd -P)"
		src="$(readlink -- "${src}")"
		[[ ${src} != /* ]] && src="${dir}/${src}"
	done
	cd -P -- "$(dirname -- "${src}")" && pwd -P
}

SCRIPT_DIR="$(resolve_script_dir)"
LIB_DIR="${SCRIPT_DIR}/lib"

# shellcheck source=lib/common.sh
source "${LIB_DIR}/common.sh"
# shellcheck source=lib/provider_base.sh
source "${LIB_DIR}/provider_base.sh"
# shellcheck source=lib/scope.sh
source "${LIB_DIR}/scope.sh"
# shellcheck source=lib/merge.sh
source "${LIB_DIR}/merge.sh"
# shellcheck source=lib/render.sh
source "${LIB_DIR}/render.sh"
# shellcheck source=lib/providers/claude_native.sh
source "${LIB_DIR}/providers/claude_native.sh"
# shellcheck source=lib/providers/orca.sh
source "${LIB_DIR}/providers/orca.sh"
# shellcheck source=lib/providers/agent_deck.sh
source "${LIB_DIR}/providers/agent_deck.sh"
# shellcheck source=lib/providers/codex_native.sh
source "${LIB_DIR}/providers/codex_native.sh"

trap cleanup_temp_files EXIT

readonly -a ALL_PROVIDERS=("claude-native" "orca" "agent-deck" "codex-native")

print_usage() {
	cat >&2 <<'EOF'
Usage: agent_status.sh [OPTIONS]

Options:
  --scope {repo,workspace,all-local}  Scope boundary (default: repo)
  --provider NAME                     Repeatable provider filter
  --include-finished                  Include retained terminal observations
  --needs-attention                   Show only sessions requiring attention
  --session ID                        Inspect one exact session ID
  --format {json,text}                Output format (default: json)
  --timeout SECONDS                   Wall-clock budget 1..60 (default: 15)
  --capabilities                      Report provider capabilities without querying
  --cwd PATH                          Target working directory (default: .)
  -h, --help                          Show this help
EOF
}

contains_item() {
	local needle="$1"
	shift
	local item
	for item in "$@"; do
		[[ ${item} == "${needle}" ]] && return 0
	done
	return 1
}

dispatch_provider() {
	local action="$1"
	local provider_id="$2"
	local is_sel="$3"
	shift 3
	case "${action}:${provider_id}" in
	cap:claude-native) provider_claude_capabilities "${is_sel}" "$@" ;;
	cap:orca) provider_orca_capabilities "${is_sel}" "$@" ;;
	cap:agent-deck) provider_agent_deck_capabilities "${is_sel}" "$@" ;;
	cap:codex-native) provider_codex_capabilities "${is_sel}" "$@" ;;
	obs:claude-native) provider_claude_observe "${is_sel}" "$@" ;;
	obs:orca) provider_orca_observe "${is_sel}" "$@" ;;
	obs:agent-deck) provider_agent_deck_observe "${is_sel}" "$@" ;;
	obs:codex-native) provider_codex_observe "${is_sel}" "$@" ;;
	*) return 2 ;;
	esac
}

forbid_ancestor_git_roots() {
	local start_dir="$1"
	local probe="${start_dir}"
	while [[ -n ${probe} && ${probe} != "/" ]]; do
		if [[ -e "${probe}/.git" ]]; then
			add_forbidden_root "${probe}"
		fi
		probe="$(dirname -- "${probe}")"
	done
}

main() {
	local opt_scope="repo"
	local opt_include_finished="false"
	local opt_needs_attention="false"
	local opt_session=""
	local opt_session_set=0
	local opt_format="json"
	local opt_timeout=15
	local opt_capabilities="false"
	local opt_cwd="."
	local -a opt_providers=()

	while [[ $# -gt 0 ]]; do
		case "$1" in
		--scope | --provider | --session | --format | --timeout | --cwd)
			[[ $# -ge 2 ]] || {
				print_usage
				return 2
			}
			case "$1" in
			--scope) opt_scope="$2" ;;
			--provider) opt_providers+=("$2") ;;
			--session)
				opt_session="$2"
				opt_session_set=1
				;;
			--format) opt_format="$2" ;;
			--timeout) opt_timeout="$2" ;;
			--cwd) opt_cwd="$2" ;;
			*) return 2 ;;
			esac
			shift 2
			;;
		--scope=* | --provider=* | --session=* | --format=* | --timeout=* | --cwd=*)
			local flag="${1%%=*}"
			local val="${1#*=}"
			case "${flag}" in
			--scope) opt_scope="${val}" ;;
			--provider) opt_providers+=("${val}") ;;
			--session)
				opt_session="${val}"
				opt_session_set=1
				;;
			--format) opt_format="${val}" ;;
			--timeout) opt_timeout="${val}" ;;
			--cwd) opt_cwd="${val}" ;;
			*) return 2 ;;
			esac
			shift
			;;
		--include-finished)
			opt_include_finished="true"
			shift
			;;
		--needs-attention)
			opt_needs_attention="true"
			shift
			;;
		--capabilities)
			opt_capabilities="true"
			shift
			;;
		-h | --help)
			print_usage
			return 0
			;;
		*)
			printf 'Unknown argument: %s\n' "$1" >&2
			print_usage
			return 2
			;;
		esac
	done

	case "${opt_scope}" in
	repo | workspace | all-local) ;;
	*)
		printf 'Invalid --scope: %s\n' "${opt_scope}" >&2
		return 2
		;;
	esac

	case "${opt_format}" in
	json | text) ;;
	*)
		printf 'Invalid --format: %s\n' "${opt_format}" >&2
		return 2
		;;
	esac

	if [[ ! ${opt_timeout} =~ ^[0-9]+$ ]] || [[ ${opt_timeout} -lt 1 || ${opt_timeout} -gt 60 ]]; then
		printf 'Invalid --timeout: %s (expected 1..60)\n' "${opt_timeout}" >&2
		return 2
	fi

	if [[ ${opt_session_set} -eq 1 && -z ${opt_session} ]]; then
		printf 'Invalid --session: selector must be non-empty\n' >&2
		return 2
	fi

	if [[ ${opt_capabilities} == "true" ]]; then
		if [[ ${opt_session_set} -eq 1 || ${opt_needs_attention} == "true" || ${opt_include_finished} == "true" ]]; then
			printf 'Incompatible flags: --capabilities cannot be combined with --session, --needs-attention, or --include-finished\n' >&2
			return 2
		fi
	fi

	if [[ ${opt_session_set} -eq 1 && ${opt_needs_attention} == "true" ]]; then
		printf 'Incompatible flags: --session cannot be combined with --needs-attention\n' >&2
		return 2
	fi

	local -a selected_providers=()
	if [[ ${#opt_providers[@]} -gt 0 ]]; then
		local p
		for p in "${opt_providers[@]}"; do
			if ! contains_item "${p}" "${ALL_PROVIDERS[@]}"; then
				printf 'Unknown provider: %s\n' "${p}" >&2
				return 2
			fi
			if [[ ${#selected_providers[@]} -eq 0 ]] || ! contains_item "${p}" "${selected_providers[@]}"; then
				selected_providers+=("${p}")
			fi
		done
	else
		selected_providers=("${ALL_PROVIDERS[@]}")
	fi

	# Sanitize PATH at startup before invoking jq, git, timeout, or any external utility.
	# For scoped modes (repo/workspace), forbid target cwd and any ancestor .git root so
	# repo-local binaries cannot shadow jq/git even when invoked from a subdirectory.
	AGENT_STATUS_FORBIDDEN_ROOTS=()
	if [[ ${opt_capabilities} != "true" && ${opt_scope} != "all-local" ]]; then
		local initial_canon_cwd=""
		initial_canon_cwd="$(canonicalize_path "${opt_cwd}" 2>/dev/null || true)"
		add_forbidden_root "${initial_canon_cwd}"
		if [[ -n ${initial_canon_cwd} ]]; then
			forbid_ancestor_git_roots "${initial_canon_cwd}"
		fi
	fi

	local sanitized_path
	sanitized_path="$(build_sanitized_path "${PATH:-}")"
	export PATH="${sanitized_path}"

	if ! resolve_trusted_bin "jq" "${PATH}" >/dev/null 2>&1; then
		printf 'agent_status.sh: trusted jq 1.6+ is required on PATH\n' >&2
		return 1
	fi

	init_temp_root

	local started_at now_mono deadline_mono
	started_at="$(utc_now_rfc3339)"
	now_mono="$(get_monotonic_secs)"
	deadline_mono=$((now_mono + opt_timeout))

	local selected_json
	selected_json="$(jq -cn '$ARGS.positional' --args "${selected_providers[@]}")"

	if [[ ${opt_capabilities} == "true" ]]; then
		local cap_reports_file
		cap_reports_file="$(make_temp_file)"

		local p
		for p in "${ALL_PROVIDERS[@]}"; do
			local is_sel=0
			contains_item "${p}" "${selected_providers[@]}" && is_sel=1
			dispatch_provider "cap" "${p}" "${is_sel}" "${PATH}" >>"${cap_reports_file}"
		done

		local observed_at cap_envelope
		observed_at="$(utc_now_rfc3339)"
		cap_envelope="$(build_empty_envelope \
			"${started_at}" "${observed_at}" "${opt_scope}" "false" "false" "${selected_json}" "" "partial" "${cap_reports_file}" "[]")"
		render_output "${opt_format}" "${cap_envelope}"
		return 0
	fi

	if ! resolve_scope "${opt_scope}" "${opt_cwd}"; then
		local err_diag_json err_providers_file observed_at err_env p
		err_diag_json="$(jq -cn --arg c "${SCOPE_ERROR_CODE}" --arg m "${SCOPE_ERROR_MSG}" \
			'[{code: $c, message: $m, provider: null}]')"
		err_providers_file="$(make_temp_file)"
		for p in "${ALL_PROVIDERS[@]}"; do
			local is_sel=0 cap_json=""
			contains_item "${p}" "${selected_providers[@]}" && is_sel=1
			cap_json="$(dispatch_provider "cap" "${p}" "${is_sel}" "${PATH}")"
			if [[ ${is_sel} -eq 1 ]]; then
				jq -c '.status = "not_authorized" | .diagnostics = []' <<<"${cap_json}" >>"${err_providers_file}"
			else
				printf '%s\n' "${cap_json}" >>"${err_providers_file}"
			fi
		done
		observed_at="$(utc_now_rfc3339)"
		err_env="$(build_empty_envelope \
			"${started_at}" "${observed_at}" "${opt_scope}" "${opt_include_finished}" "${opt_needs_attention}" \
			"${selected_json}" "${opt_session}" "unavailable" "${err_providers_file}" "${err_diag_json}")"
		render_output "${opt_format}" "${err_env}"
		return 2
	fi

	if [[ ${opt_scope} != "all-local" ]]; then
		add_forbidden_root "${SCOPE_REPO_TOPLEVEL}"
		if [[ ${#SCOPE_WORKTREE_ROOTS[@]} -gt 0 ]]; then
			local wt_item
			for wt_item in "${SCOPE_WORKTREE_ROOTS[@]}"; do
				add_forbidden_root "${wt_item}"
			done
		fi
		sanitized_path="$(build_sanitized_path "${PATH:-}")"
		export PATH="${sanitized_path}"
	fi

	local providers_file obs_file global_diags_file
	providers_file="$(make_temp_file)"
	obs_file="$(make_temp_file)"
	global_diags_file="$(make_temp_file)"

	if [[ ${SCOPE_SCOPE_TRUNCATED} -eq 1 ]]; then
		jq -cn '{
			code: "output_limit",
			message: "Worktree list exceeded 20-root limit; repository scope coverage is partial.",
			provider: null
		}' >>"${global_diags_file}"
	fi

	local p
	for p in "${ALL_PROVIDERS[@]}"; do
		local is_sel=0
		contains_item "${p}" "${selected_providers[@]}" && is_sel=1
		dispatch_provider "obs" "${p}" "${is_sel}" "${opt_scope}" "${opt_include_finished}" \
			"${deadline_mono}" "${PATH}" "${providers_file}" "${obs_file}"
	done

	local observed_at final_envelope exit_code
	observed_at="$(utc_now_rfc3339)"
	final_envelope="$(build_final_envelope \
		"${started_at}" "${observed_at}" "${opt_scope}" "${opt_include_finished}" "${opt_needs_attention}" \
		"${selected_json}" "${opt_session}" "${providers_file}" "${obs_file}" "${global_diags_file}" "${SCOPE_SCOPE_TRUNCATED}")"

	exit_code="$(determine_exit_code "${final_envelope}")"
	render_output "${opt_format}" "${final_envelope}"
	return "${exit_code}"
}

main "$@"
