# shellcheck shell=bash
# Git repository, linked worktree, and workspace containment resolver.
# shellcheck disable=SC2034,SC2310

AGENT_STATUS_MAX_WORKTREES=20

# Globals populated by resolve_scope:
SCOPE_KIND=""
SCOPE_CWD=""
SCOPE_REPO_TOPLEVEL=""
SCOPE_GIT_COMMON_DIR=""
SCOPE_SCOPE_TRUNCATED=0
SCOPE_ERROR_CODE=""
SCOPE_ERROR_MSG=""
declare -a SCOPE_WORKTREE_ROOTS=()
declare -a SCOPE_WORKTREE_BRANCHES=()

# Cached git binary and per-run workspace classification cache:
AGENT_STATUS_GIT_CACHE_KEY=""
AGENT_STATUS_GIT_BIN=""
declare -A SCOPE_CLASSIFY_CACHE=()
WS_AUTHORIZED=0
WS_JSON=""

readonly AGENT_STATUS_UNAUTH_WS_JSON='{"authorized":false,"relationship":"unknown","relative_path":null,"branch":null}'

run_clean_git() {
	local target_dir="$1"
	shift
	local cache_key="${PATH:-}|${#AGENT_STATUS_FORBIDDEN_ROOTS[@]}"
	if [[ ${AGENT_STATUS_GIT_CACHE_KEY} != "${cache_key}" ]]; then
		AGENT_STATUS_GIT_BIN="$(resolve_trusted_bin "git" "${PATH:-}" 2>/dev/null || true)"
		AGENT_STATUS_GIT_CACHE_KEY="${cache_key}"
	fi
	[[ -n ${AGENT_STATUS_GIT_BIN} ]] || return 127
	env \
		-u GIT_DIR \
		-u GIT_WORK_TREE \
		-u GIT_INDEX_FILE \
		-u GIT_OBJECT_DIRECTORY \
		-u GIT_ALTERNATE_OBJECT_DIRECTORIES \
		-u GIT_COMMON_DIR \
		GIT_TERMINAL_PROMPT=0 \
		"${AGENT_STATUS_GIT_BIN}" -C "${target_dir}" "$@"
}

git_common_dir_for_dir() {
	local dir="$1"
	local common_dir=""
	if common_dir="$(run_clean_git "${dir}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"; then
		canonicalize_path "${common_dir}" 2>/dev/null || printf '%s' "${common_dir}"
		return 0
	fi
	if common_dir="$(run_clean_git "${dir}" rev-parse --git-common-dir 2>/dev/null)"; then
		if [[ ${common_dir} != /* ]]; then
			common_dir="${dir}/${common_dir}"
		fi
		canonicalize_path "${common_dir}" 2>/dev/null || printf '%s' "${common_dir}"
		return 0
	fi
	return 1
}

git_toplevel_for_dir() {
	local dir="$1"
	local top=""
	if top="$(run_clean_git "${dir}" rev-parse --show-toplevel 2>/dev/null)"; then
		canonicalize_path "${top}" 2>/dev/null || printf '%s' "${top}"
		return 0
	fi
	return 1
}

parse_git_worktrees() {
	local target_dir="$1"
	local current_top="$2"
	local tmp_porcelain
	tmp_porcelain="$(make_temp_file)"

	if ! run_clean_git "${target_dir}" worktree list --porcelain -z >"${tmp_porcelain}" 2>/dev/null; then
		SCOPE_WORKTREE_ROOTS=("${current_top}")
		local br=""
		br="$(run_clean_git "${target_dir}" symbolic-ref --short HEAD 2>/dev/null || true)"
		SCOPE_WORKTREE_BRANCHES=("${br}")
		return 0
	fi

	local -a parsed_roots=()
	local -a parsed_branches=()
	local wt_path="" wt_branch="" wt_detached=0 token=""
	while IFS= read -r -d '' token || [[ -n ${wt_path} ]]; do
		if [[ -z ${token} ]]; then
			if [[ -n ${wt_path} ]]; then
				local canon_wt=""
				if [[ -d ${wt_path} ]]; then
					canon_wt="$(canonicalize_path "${wt_path}" 2>/dev/null || true)"
				fi
				if [[ -n ${canon_wt} ]]; then
					parsed_roots+=("${canon_wt}")
					if [[ ${wt_detached} -eq 1 ]]; then
						parsed_branches+=("")
					else
						parsed_branches+=("${wt_branch}")
					fi
				fi
			fi
			wt_path=""
			wt_branch=""
			wt_detached=0
			continue
		fi
		case "${token}" in
		worktree\ *) wt_path="${token#worktree }" ;;
		branch\ refs/heads/*) wt_branch="${token#branch refs/heads/}" ;;
		branch\ *) wt_branch="${token#branch }" ;;
		detached) wt_detached=1 ;;
		*) ;;
		esac
	done <"${tmp_porcelain}"

	if [[ ${#parsed_roots[@]} -eq 0 ]]; then
		local br=""
		br="$(run_clean_git "${target_dir}" symbolic-ref --short HEAD 2>/dev/null || true)"
		SCOPE_WORKTREE_ROOTS=("${current_top}")
		SCOPE_WORKTREE_BRANCHES=("${br}")
		return 0
	fi

	# Enforce max 20 worktrees while ensuring current_top is always included.
	local -a final_roots=()
	local -a final_branches=()
	local idx=0 current_added=0

	for idx in "${!parsed_roots[@]}"; do
		if [[ ${parsed_roots[${idx}]} == "${current_top}" ]]; then
			final_roots+=("${parsed_roots[${idx}]}")
			final_branches+=("${parsed_branches[${idx}]}")
			current_added=1
			break
		fi
	done

	for idx in "${!parsed_roots[@]}"; do
		if [[ ${current_added} -eq 1 && ${parsed_roots[${idx}]} == "${current_top}" ]]; then
			continue
		fi
		if [[ ${#final_roots[@]} -ge ${AGENT_STATUS_MAX_WORKTREES} ]]; then
			SCOPE_SCOPE_TRUNCATED=1
			break
		fi
		final_roots+=("${parsed_roots[${idx}]}")
		final_branches+=("${parsed_branches[${idx}]}")
	done

	SCOPE_WORKTREE_ROOTS=("${final_roots[@]}")
	SCOPE_WORKTREE_BRANCHES=("${final_branches[@]}")
}

resolve_scope() {
	local requested_scope="$1"
	local requested_cwd="$2"

	SCOPE_KIND="${requested_scope}"
	SCOPE_CWD=""
	SCOPE_REPO_TOPLEVEL=""
	SCOPE_GIT_COMMON_DIR=""
	SCOPE_SCOPE_TRUNCATED=0
	SCOPE_ERROR_CODE=""
	SCOPE_ERROR_MSG=""
	SCOPE_WORKTREE_ROOTS=()
	SCOPE_WORKTREE_BRANCHES=()
	SCOPE_CLASSIFY_CACHE=()

	if [[ ! -d ${requested_cwd} ]]; then
		SCOPE_ERROR_CODE="scope_unresolved"
		SCOPE_ERROR_MSG="Requested working directory does not exist or is inaccessible."
		return 1
	fi

	local canon_cwd=""
	if ! canon_cwd="$(canonicalize_path "${requested_cwd}")"; then
		SCOPE_ERROR_CODE="scope_unresolved"
		SCOPE_ERROR_MSG="Failed to resolve canonical path for requested working directory."
		return 1
	fi
	SCOPE_CWD="${canon_cwd}"

	case "${requested_scope}" in
	repo)
		if ! resolve_trusted_bin "git" "${PATH:-}" >/dev/null 2>&1; then
			SCOPE_ERROR_CODE="scope_unresolved"
			SCOPE_ERROR_MSG="Trusted git executable is required to resolve repository scope."
			return 1
		fi
		local toplevel="" common_dir=""
		if ! toplevel="$(git_toplevel_for_dir "${canon_cwd}")"; then
			SCOPE_ERROR_CODE="scope_unresolved"
			SCOPE_ERROR_MSG="Current directory is not inside an accessible Git repository."
			return 1
		fi
		if ! common_dir="$(git_common_dir_for_dir "${canon_cwd}")"; then
			SCOPE_ERROR_CODE="scope_unresolved"
			SCOPE_ERROR_MSG="Unable to determine canonical Git common directory."
			return 1
		fi
		SCOPE_REPO_TOPLEVEL="${toplevel}"
		SCOPE_GIT_COMMON_DIR="${common_dir}"
		parse_git_worktrees "${canon_cwd}" "${toplevel}"
		return 0
		;;
	workspace | all-local)
		if [[ ${requested_scope} == "workspace" ]]; then
			SCOPE_WORKTREE_ROOTS=("${canon_cwd}")
			SCOPE_WORKTREE_BRANCHES=("")
		fi
		SCOPE_GIT_COMMON_DIR="$(git_common_dir_for_dir "${canon_cwd}" 2>/dev/null || true)"
		SCOPE_REPO_TOPLEVEL="$(git_toplevel_for_dir "${canon_cwd}" 2>/dev/null || true)"
		return 0
		;;
	*)
		SCOPE_ERROR_CODE="scope_unresolved"
		SCOPE_ERROR_MSG="Unsupported scope requested."
		return 1
		;;
	esac
}

init_query_roots() {
	local scope="$1"
	QUERY_ROOTS=()
	if [[ ${scope} == "all-local" ]]; then
		QUERY_ROOTS+=("")
	else
		QUERY_ROOTS=("${SCOPE_WORKTREE_ROOTS[@]}")
	fi
}

has_nested_independent_repo() {
	local candidate_dir="$1"
	local root_dir="$2"
	local expected_common_dir="$3"

	local probe="${candidate_dir}"
	while [[ ${probe} != "${root_dir}" && ${probe} != "/" ]]; do
		if [[ -e "${probe}/.git" ]]; then
			if [[ -z ${expected_common_dir} ]]; then
				return 0
			fi
			local nested_common=""
			nested_common="$(git_common_dir_for_dir "${probe}" 2>/dev/null || true)"
			if [[ -z ${nested_common} || ${nested_common} != "${expected_common_dir}" ]]; then
				return 0
			fi
		fi
		probe="$(dirname -- "${probe}")"
	done
	return 1
}

set_unauth_workspace() {
	local cache_key="$1"
	WS_AUTHORIZED=0
	WS_JSON="${AGENT_STATUS_UNAUTH_WS_JSON}"
	SCOPE_CLASSIFY_CACHE["${cache_key}"]="0|${WS_JSON}"
}

# Classify a provider-reported cwd against the resolved scope (memoized).
# Sets globals: WS_AUTHORIZED (1|0) and WS_JSON.
classify_session_workspace() {
	local raw_session_cwd="${1:-}"
	local raw_provider_branch="${2:-}"
	local cache_key="${SCOPE_KIND}|${SCOPE_CWD}|${raw_session_cwd}|${raw_provider_branch}"

	if [[ -n ${SCOPE_CLASSIFY_CACHE["${cache_key}"]+x} ]]; then
		local cached="${SCOPE_CLASSIFY_CACHE["${cache_key}"]}"
		WS_AUTHORIZED="${cached%%|*}"
		WS_JSON="${cached#*|}"
		return 0
	fi

	local relationship="unknown" rel_raw="" branch_raw="" has_rel=0
	local canon_sess=""
	if [[ -n ${raw_session_cwd} && ${raw_session_cwd} == /* && -d ${raw_session_cwd} ]]; then
		canon_sess="$(canonicalize_path "${raw_session_cwd}" 2>/dev/null || true)"
	fi

	case "${SCOPE_KIND}" in
	all-local)
		relationship="all_local"
		branch_raw="${raw_provider_branch}"
		if [[ -n ${canon_sess} ]] && path_is_within "${canon_sess}" "${SCOPE_CWD}"; then
			has_rel=1
			if [[ ${canon_sess} == "${SCOPE_CWD}" ]]; then
				rel_raw="."
			else
				rel_raw="${canon_sess#"${SCOPE_CWD%/}/"}"
			fi
		fi
		;;
	workspace)
		if [[ -z ${canon_sess} ]] || ! path_is_within "${canon_sess}" "${SCOPE_CWD}" ||
			has_nested_independent_repo "${canon_sess}" "${SCOPE_CWD}" "${SCOPE_GIT_COMMON_DIR}"; then
			set_unauth_workspace "${cache_key}"
			return 0
		fi
		has_rel=1
		branch_raw="${raw_provider_branch}"
		if [[ ${canon_sess} == "${SCOPE_CWD}" ]]; then
			relationship="workspace_root"
			rel_raw="."
		else
			relationship="subdirectory"
			rel_raw="${canon_sess#"${SCOPE_CWD%/}/"}"
		fi
		;;
	repo)
		if [[ -z ${canon_sess} ]]; then
			set_unauth_workspace "${cache_key}"
			return 0
		fi
		# Pick the longest matching worktree root so nested linked worktrees
		# (e.g. .claude/worktrees/feat1) are not shadowed by checkout_root.
		local matched_idx=-1 matched_len=-1 idx=0 wt_root=""
		for idx in "${!SCOPE_WORKTREE_ROOTS[@]}"; do
			wt_root="${SCOPE_WORKTREE_ROOTS[${idx}]}"
			if path_is_within "${canon_sess}" "${wt_root}" && [[ ${#wt_root} -gt ${matched_len} ]]; then
				matched_idx="${idx}"
				matched_len=${#wt_root}
			fi
		done
		if [[ ${matched_idx} -lt 0 ]]; then
			set_unauth_workspace "${cache_key}"
			return 0
		fi
		wt_root="${SCOPE_WORKTREE_ROOTS[${matched_idx}]}"
		if has_nested_independent_repo "${canon_sess}" "${wt_root}" "${SCOPE_GIT_COMMON_DIR}"; then
			set_unauth_workspace "${cache_key}"
			return 0
		fi
		has_rel=1
		branch_raw="${SCOPE_WORKTREE_BRANCHES[${matched_idx}]:-}"
		[[ -z ${branch_raw} ]] && branch_raw="${raw_provider_branch}"
		if [[ ${wt_root} == "${SCOPE_REPO_TOPLEVEL}" ]]; then
			if [[ ${canon_sess} == "${SCOPE_REPO_TOPLEVEL}" ]]; then
				relationship="checkout_root"
				rel_raw="."
			else
				relationship="subdirectory"
				rel_raw="${canon_sess#"${SCOPE_REPO_TOPLEVEL}/"}"
			fi
		else
			relationship="linked_worktree"
			if [[ ${canon_sess} == "${wt_root}" ]]; then
				rel_raw="."
			else
				rel_raw="${canon_sess#"${wt_root}/"}"
			fi
		fi
		;;
	*)
		set_unauth_workspace "${cache_key}"
		return 0
		;;
	esac

	WS_AUTHORIZED=1
	WS_JSON="$(jq -cn \
		--arg rel_kind "${relationship}" \
		--arg rel_raw "${rel_raw}" \
		--argjson has_rel "${has_rel}" \
		--arg br_raw "${branch_raw}" '
		'"${AGENT_STATUS_JQ_HELPERS}"'
		{
			authorized: true,
			relationship: $rel_kind,
			relative_path: (if $has_rel == 1 then ($rel_raw | sanitize) else null end),
			branch: clean_nonempty($br_raw)
		}
	')"
	SCOPE_CLASSIFY_CACHE["${cache_key}"]="1|${WS_JSON}"
	return 0
}
