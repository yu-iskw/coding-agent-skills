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
AGENT_STATUS_TIMEOUT_CACHE_KEY=""
AGENT_STATUS_TIMEOUT_BIN=""

# Shared jq helpers reused across sanitization, rendering, and all provider adapters.
read -r -d '' AGENT_STATUS_JQ_HELPERS <<'EOF' || true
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

def to_rfc3339_any($val):
	if ($val | type) == "string" then
		($val | sanitize) as $s |
		(try ($s | capture("^(?<base>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\\.[0-9]+)?(?<tz>Z|(?<sign>[+-])(?<hh>[0-9]{2}):(?<mm>[0-9]{2}))$")) catch null) as $m |
		if $m == null then null
		else
			(try (($m.base + "Z") | fromdateiso8601) catch null) as $ep |
			if $ep == null then null
			elif $m.tz == "Z" then ($ep | strftime("%Y-%m-%dT%H:%M:%SZ"))
			elif ($m.hh | tonumber) > 23 or ($m.mm | tonumber) > 59 then null
			else
				(($m.hh | tonumber) * 3600 + ($m.mm | tonumber) * 60) as $off |
				(($ep + (if $m.sign == "+" then -$off else $off end)) | strftime("%Y-%m-%dT%H:%M:%SZ"))
			end
		end
	elif ($val | type) == "number" and $val > 0 and $val < 4102444800000 then
		(if $val > 4102444800 then (($val / 1000) | floor | strftime("%Y-%m-%dT%H:%M:%SZ"))
		 else ($val | floor | strftime("%Y-%m-%dT%H:%M:%SZ")) end)
	else null end;
EOF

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

provider_budget_secs() {
	local deadline_secs="$1"
	local now_secs rem
	now_secs="$(get_monotonic_secs)"
	rem=$((deadline_secs - now_secs))
	if [[ ${rem} -lt 0 ]]; then
		rem=0
	elif [[ ${rem} -gt ${AGENT_STATUS_PROVIDER_TIMEOUT_CAP} ]]; then
		rem=${AGENT_STATUS_PROVIDER_TIMEOUT_CAP}
	fi
	printf '%s' "${rem}"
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
	# POSIX symlink resolution fallback for non-directory targets (e.g. stock macOS).
	local probe="${raw_path}" hops=0 dir="" base="" target=""
	while [[ -L ${probe} && ${hops} -lt 40 ]]; do
		dir="$(cd -P -- "$(dirname -- "${probe}")" 2>/dev/null && pwd -P)" || return 1
		target="$(readlink -- "${probe}" 2>/dev/null)" || return 1
		if [[ ${target} == /* ]]; then
			probe="${target}"
		else
			probe="${dir}/${target}"
		fi
		hops=$((hops + 1))
	done
	[[ ! -L ${probe} && -e ${probe} ]] || return 1
	if [[ -d ${probe} ]]; then
		cd -P -- "${probe}" 2>/dev/null && pwd -P
		return
	fi
	dir="$(cd -P -- "$(dirname -- "${probe}")" 2>/dev/null && pwd -P)" || return 1
	base="$(basename -- "${probe}")"
	printf '%s/%s' "${dir%/}" "${base}"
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
		return
	fi
	[[ ${clean_candidate} == "${clean_root}" || ${clean_candidate} == "${clean_root}/"* ]]
}

add_forbidden_root() {
	local root="$1"
	if [[ -n ${root} && ${root} != "/" ]]; then
		AGENT_STATUS_FORBIDDEN_ROOTS+=("${root}")
	fi
}

is_forbidden_path() {
	local canon_path="$1"
	local root
	for root in "${AGENT_STATUS_FORBIDDEN_ROOTS[@]}"; do
		[[ -z ${root} ]] && continue
		if path_is_within "${canon_path}" "${root}"; then
			return 0
		fi
	done
	return 1
}

sanitize_display_str() {
	local raw="$1"
	[[ -z ${raw} ]] && return 0
	printf '%s' "${raw}" | jq -rRs "${AGENT_STATUS_JQ_HELPERS} sanitize"
}

build_sanitized_path() {
	local raw_path="${1:-${PATH:-}}"
	local -a entries=()
	local -a kept=()
	local entry canon_entry
	IFS=':' read -r -a entries <<<"${raw_path}"

	for entry in "${entries[@]}"; do
		[[ -z ${entry} || ${entry} == "." || ${entry} == ".." ]] && continue
		[[ ${entry} == /* ]] || continue
		[[ -d ${entry} ]] || continue
		canon_entry="$(canonicalize_path "${entry}" 2>/dev/null || true)"
		[[ -n ${canon_entry} ]] || continue
		is_forbidden_path "${canon_entry}" && continue
		kept+=("${canon_entry}")
	done

	local IFS=':'
	printf '%s' "${kept[*]:-}"
}

resolve_trusted_bin() {
	local cmd_name="$1"
	local sanitized_path="${2:-${PATH:-}}"
	local -a dirs=()
	local dir candidate canon_bin

	[[ -z ${cmd_name} || ${cmd_name} == */* ]] && return 1
	IFS=':' read -r -a dirs <<<"${sanitized_path}"
	for dir in "${dirs[@]}"; do
		[[ -z ${dir} || ${dir} != /* ]] && continue
		candidate="${dir}/${cmd_name}"
		[[ -f ${candidate} && -x ${candidate} ]] || continue
		canon_bin="$(canonicalize_path "${candidate}" 2>/dev/null || true)"
		[[ -n ${canon_bin} ]] || continue
		is_forbidden_path "${canon_bin}" && continue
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

# Run a command safely without shell interpolation, closed stdin, monotonic timeout,
# and streaming stdout/stderr byte caps.
# Sets: RUNNER_EXIT_CODE, RUNNER_TIMED_OUT (0|1), RUNNER_STDOUT_TRUNCATED (0|1), RUNNER_STDERR_TRUNCATED (0|1)
run_bounded_cmd() {
	local timeout_secs="$1"
	local max_out="$2"
	local max_err="$3"
	local out_file="$4"
	local err_file="$5"
	shift 5
	[[ ${1:-} == "--" ]] && shift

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

	local cache_key="${PATH:-}|${#AGENT_STATUS_FORBIDDEN_ROOTS[@]}"
	if [[ ${AGENT_STATUS_TIMEOUT_CACHE_KEY} != "${cache_key}" ]]; then
		AGENT_STATUS_TIMEOUT_BIN="$(resolve_trusted_bin "timeout" "${PATH:-}" 2>/dev/null || resolve_trusted_bin "gtimeout" "${PATH:-}" 2>/dev/null || true)"
		AGENT_STATUS_TIMEOUT_CACHE_KEY="${cache_key}"
	fi

	local tmp_dir err_fifo raw_out raw_err err_pid
	tmp_dir="$(make_temp_dir)"
	err_fifo="${tmp_dir}/stderr.fifo"
	raw_out="${tmp_dir}/stdout.raw"
	raw_err="${tmp_dir}/stderr.raw"
	mkfifo "${err_fifo}"

	# Drain any excess stderr to /dev/null after capping so noisy children do not get SIGPIPE.
	{
		head -c "$((max_err + 1))" >"${raw_err}"
		cat >/dev/null
	} <"${err_fifo}" &
	err_pid=$!

	local cmd_rc=0
	set +e
	if [[ -n ${AGENT_STATUS_TIMEOUT_BIN} ]]; then
		"${AGENT_STATUS_TIMEOUT_BIN}" --kill-after=1s "${timeout_secs}s" "$@" </dev/null 2>"${err_fifo}" |
			head -c "$((max_out + 1))" >"${raw_out}"
		cmd_rc=${PIPESTATUS[0]}
	else
		local out_fifo="${tmp_dir}/stdout.fifo"
		local timed_flag="${tmp_dir}/timed_out"
		mkfifo "${out_fifo}"
		head -c "$((max_out + 1))" <"${out_fifo}" >"${raw_out}" &
		local out_pid=$!
		"$@" </dev/null >"${out_fifo}" 2>"${err_fifo}" &
		local child_pid=$!
		(
			sleep "${timeout_secs}"
			if kill -0 "${child_pid}" 2>/dev/null; then
				: >"${timed_flag}"
				kill -TERM "${child_pid}" 2>/dev/null || true
				sleep 1
				kill -KILL "${child_pid}" 2>/dev/null || true
			fi
		) &
		local watch_pid=$!
		wait "${child_pid}"
		cmd_rc=$?
		kill "${watch_pid}" 2>/dev/null || true
		wait "${watch_pid}" 2>/dev/null || true
		wait "${out_pid}" 2>/dev/null || true
		[[ -f ${timed_flag} ]] && cmd_rc=124
	fi
	set -e

	wait "${err_pid}" 2>/dev/null || true

	local out_bytes=0 err_bytes=0
	[[ -f ${raw_out} ]] && out_bytes="$(wc -c <"${raw_out}")"
	[[ -f ${raw_err} ]] && err_bytes="$(wc -c <"${raw_err}")"

	if [[ ${out_bytes} -gt ${max_out} ]]; then
		RUNNER_STDOUT_TRUNCATED=1
		head -c "${max_out}" "${raw_out}" >"${out_file}"
	elif [[ -f ${raw_out} ]]; then
		mv -- "${raw_out}" "${out_file}"
	else
		: >"${out_file}"
	fi

	if [[ ${err_bytes} -gt ${max_err} ]]; then
		RUNNER_STDERR_TRUNCATED=1
		head -c "${max_err}" "${raw_err}" >"${err_file}"
	elif [[ -f ${raw_err} ]]; then
		mv -- "${raw_err}" "${err_file}"
	else
		: >"${err_file}"
	fi

	rm -rf -- "${tmp_dir}"

	RUNNER_EXIT_CODE="${cmd_rc}"
	if [[ ${cmd_rc} -eq 124 || ${cmd_rc} -eq 137 ]]; then
		RUNNER_TIMED_OUT=1
	elif [[ ${RUNNER_STDOUT_TRUNCATED} -eq 1 ]]; then
		RUNNER_EXIT_CODE=0
	fi
	return 0
}
