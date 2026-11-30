# shellcheck shell=bash
# Common runtime utilities, sanitized PATH resolution, and bounded command execution.
# shellcheck disable=SC2034,SC2310,SC2311,SC2312

AGENT_STATUS_MAX_STDOUT_BYTES=5242880
AGENT_STATUS_MAX_STDERR_BYTES=65536
AGENT_STATUS_PROVIDER_TIMEOUT_CAP=5
AGENT_STATUS_MAX_RECORDS=1000
AGENT_STATUS_STALE_THRESHOLD_SECS=30

AGENT_STATUS_TMP_ROOT=""
declare -a AGENT_STATUS_FORBIDDEN_ROOTS=()

init_temp_root() {
	if [[ -z ${AGENT_STATUS_TMP_ROOT} ]]; then
		AGENT_STATUS_TMP_ROOT="$(mktemp -d)"
	fi
}

make_temp_file() {
	init_temp_root
	mktemp "${AGENT_STATUS_TMP_ROOT}/tmp.XXXXXX"
}

make_temp_dir() {
	init_temp_root
	mktemp -d "${AGENT_STATUS_TMP_ROOT}/dir.XXXXXX"
}

cleanup_temp_files() {
	if [[ -n ${AGENT_STATUS_TMP_ROOT:-} && -d ${AGENT_STATUS_TMP_ROOT} ]]; then
		rm -rf -- "${AGENT_STATUS_TMP_ROOT}"
	fi
}

utc_now_rfc3339() {
	date -u '+%Y-%m-%dT%H:%M:%SZ'
}

get_monotonic_secs() {
	local uptime_line int_secs
	if [[ -r /proc/uptime ]]; then
		IFS=' ' read -r uptime_line _ </proc/uptime || true
		int_secs="${uptime_line%%.*}"
		if [[ ${int_secs} =~ ^[0-9]+$ ]]; then
			printf '%s' "${int_secs}"
			return 0
		fi
	fi
	if [[ -n ${EPOCHSECONDS:-} ]]; then
		printf '%s' "${EPOCHSECONDS}"
		return 0
	fi
	date '+%s'
}

remaining_budget_secs() {
	local deadline_secs="$1"
	local now_secs rem
	now_secs="$(get_monotonic_secs)"
	rem=$((deadline_secs - now_secs))
	if [[ ${rem} -lt 0 ]]; then
		rem=0
	fi
	printf '%s' "${rem}"
}

provider_budget_secs() {
	local deadline_secs="$1"
	local rem
	rem="$(remaining_budget_secs "${deadline_secs}")"
	if [[ ${rem} -gt ${AGENT_STATUS_PROVIDER_TIMEOUT_CAP} ]]; then
		printf '%s' "${AGENT_STATUS_PROVIDER_TIMEOUT_CAP}"
	else
		printf '%s' "${rem}"
	fi
}

canonicalize_path() {
	local raw_path="$1"
	local resolved=""
	if [[ -d ${raw_path} ]]; then
		if resolved="$(cd -P -- "${raw_path}" 2>/dev/null && pwd -P)"; then
			printf '%s' "${resolved}"
			return 0
		fi
	fi
	if command -v realpath >/dev/null 2>&1; then
		if resolved="$(realpath -e -- "${raw_path}" 2>/dev/null)"; then
			printf '%s' "${resolved}"
			return 0
		fi
	fi
	return 1
}

path_is_within() {
	local candidate="$1"
	local root="$2"
	local clean_candidate="${candidate%/}"
	local clean_root="${root%/}"
	[[ -z ${clean_candidate} ]] && clean_candidate="/"
	[[ -z ${clean_root} ]] && clean_root="/"

	if [[ ${clean_root} == "/" ]]; then
		[[ ${clean_candidate} == /* ]]
		return $?
	fi
	[[ ${clean_candidate} == "${clean_root}" || ${clean_candidate} == "${clean_root}/"* ]]
}

add_forbidden_root() {
	local root="$1"
	if [[ -n ${root} && ${root} != "/" ]]; then
		AGENT_STATUS_FORBIDDEN_ROOTS+=("${root}")
	fi
}

sanitize_display_str() {
	local raw="$1"
	printf '%s' "${raw}" | jq -Rr '
		gsub("\u001b\\[[0-9;?]*[ -/]*[@-~]"; "")
		| gsub("\u001b\\][^\u0007\u001b]*(\u0007|\u001b\\\\)"; "")
		| gsub("[\u0000-\u001f\u007f]"; " ")
		| gsub("[\u200e\u200f\u202a-\u202e\u2066-\u2069]"; "")
		| gsub("  +"; " ")
		| sub("^ +"; "")
		| sub(" +$"; "")
	'
}

build_sanitized_path() {
	local raw_path="${1:-${PATH:-}}"
	local -a kept=()
	local entry canon_entry root blocked
	local IFS=':'

	for entry in ${raw_path}; do
		[[ -z ${entry} || ${entry} == "." || ${entry} == ".." ]] && continue
		[[ ${entry} == /* ]] || continue
		[[ -d ${entry} ]] || continue
		canon_entry="$(canonicalize_path "${entry}" 2>/dev/null || true)"
		[[ -n ${canon_entry} ]] || continue

		blocked=0
		for root in "${AGENT_STATUS_FORBIDDEN_ROOTS[@]}"; do
			[[ -z ${root} ]] && continue
			if path_is_within "${canon_entry}" "${root}"; then
				blocked=1
				break
			fi
		done
		[[ ${blocked} -eq 1 ]] && continue
		kept+=("${canon_entry}")
	done

	local out=""
	local item
	for item in "${kept[@]}"; do
		if [[ -z ${out} ]]; then
			out="${item}"
		else
			out="${out}:${item}"
		fi
	done
	printf '%s' "${out}"
}

resolve_trusted_bin() {
	local cmd_name="$1"
	local sanitized_path="${2:-${PATH:-}}"
	local dir candidate canon_bin root blocked
	local IFS=':'

	[[ -z ${cmd_name} || ${cmd_name} == */* ]] && return 1
	for dir in ${sanitized_path}; do
		[[ -z ${dir} || ${dir} != /* ]] && continue
		candidate="${dir}/${cmd_name}"
		[[ -f ${candidate} && -x ${candidate} ]] || continue
		canon_bin="$(canonicalize_path "${candidate}" 2>/dev/null || true)"
		[[ -n ${canon_bin} ]] || continue

		blocked=0
		for root in "${AGENT_STATUS_FORBIDDEN_ROOTS[@]}"; do
			[[ -z ${root} ]] && continue
			if path_is_within "${canon_bin}" "${root}"; then
				blocked=1
				break
			fi
		done
		[[ ${blocked} -eq 1 ]] && continue

		printf '%s' "${candidate}"
		return 0
	done
	return 1
}

help_has_flag() {
	local help_file="$1"
	local flag_name="$2"
	grep -Eq -- "(^|[[:space:],])${flag_name}([[:space:],=]|$)" "${help_file}"
}

find_timeout_bin() {
	local bin=""
	bin="$(resolve_trusted_bin "timeout" "${PATH:-}" 2>/dev/null || true)"
	if [[ -z ${bin} ]]; then
		bin="$(resolve_trusted_bin "gtimeout" "${PATH:-}" 2>/dev/null || true)"
	fi
	printf '%s' "${bin}"
}

# Run a command safely without shell interpolation, closed stdin, monotonic timeout,
# and streaming stdout/stderr byte caps.
# Sets global variables:
#   RUNNER_EXIT_CODE, RUNNER_TIMED_OUT (0|1), RUNNER_STDOUT_TRUNCATED (0|1), RUNNER_STDERR_TRUNCATED (0|1)
run_bounded_cmd() {
	local timeout_secs="$1"
	local max_out="$2"
	local max_err="$3"
	local out_file="$4"
	local err_file="$5"
	shift 5
	if [[ ${1:-} == "--" ]]; then
		shift
	fi

	RUNNER_EXIT_CODE=1
	RUNNER_TIMED_OUT=0
	RUNNER_STDOUT_TRUNCATED=0
	RUNNER_STDERR_TRUNCATED=0

	if [[ ${timeout_secs} -le 0 ]]; then
		RUNNER_TIMED_OUT=1
		RUNNER_EXIT_CODE=124
		: >"${out_file}"
		: >"${err_file}"
		return 0
	fi

	local tmp_dir err_fifo raw_out raw_err err_pid timeout_bin
	tmp_dir="$(make_temp_dir)"
	err_fifo="${tmp_dir}/stderr.fifo"
	raw_out="${tmp_dir}/stdout.raw"
	raw_err="${tmp_dir}/stderr.raw"
	mkfifo "${err_fifo}"

	head -c "$((max_err + 1))" <"${err_fifo}" >"${raw_err}" &
	err_pid=$!

	timeout_bin="$(find_timeout_bin)"
	local cmd_rc=0
	set +e
	if [[ -n ${timeout_bin} ]]; then
		"${timeout_bin}" --kill-after=1s "${timeout_secs}s" "$@" </dev/null 2>"${err_fifo}" |
			head -c "$((max_out + 1))" >"${raw_out}"
		cmd_rc=${PIPESTATUS[0]}
	else
		"$@" </dev/null 2>"${err_fifo}" |
			head -c "$((max_out + 1))" >"${raw_out}"
		cmd_rc=${PIPESTATUS[0]}
	fi
	set -e

	wait "${err_pid}" 2>/dev/null || true

	local out_bytes=0 err_bytes=0
	if [[ -f ${raw_out} ]]; then
		out_bytes="$(wc -c <"${raw_out}")"
	fi
	if [[ -f ${raw_err} ]]; then
		err_bytes="$(wc -c <"${raw_err}")"
	fi

	if [[ ${out_bytes} -gt ${max_out} ]]; then
		RUNNER_STDOUT_TRUNCATED=1
		head -c "${max_out}" "${raw_out}" >"${out_file}"
	elif [[ -f ${raw_out} ]]; then
		cp -- "${raw_out}" "${out_file}"
	else
		: >"${out_file}"
	fi

	if [[ ${err_bytes} -gt ${max_err} ]]; then
		RUNNER_STDERR_TRUNCATED=1
		head -c "${max_err}" "${raw_err}" >"${err_file}"
	elif [[ -f ${raw_err} ]]; then
		cp -- "${raw_err}" "${err_file}"
	else
		: >"${err_file}"
	fi

	if [[ ${cmd_rc} -eq 124 || ${cmd_rc} -eq 137 ]]; then
		RUNNER_TIMED_OUT=1
		RUNNER_EXIT_CODE="${cmd_rc}"
	elif [[ ${RUNNER_STDOUT_TRUNCATED} -eq 1 ]]; then
		RUNNER_EXIT_CODE=0
	else
		RUNNER_EXIT_CODE="${cmd_rc}"
	fi
	return 0
}
