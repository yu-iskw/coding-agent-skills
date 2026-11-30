# shellcheck shell=bash
# Runner & security tests: untrusted PATH shadowing, symlinked repo binary,
# closed stdin, timeout enforcement, and stdout/stderr byte caps.
# shellcheck disable=SC2016

test_runner_suite() {
	local base
	base="$(make_test_dir)"
	local repo="${base}/repo"
	local safe_bin="${base}/safe-bin"
	local evil_bin="${repo}/bin"
	local sym_bin="${base}/sym-bin"
	local marker="${base}/pwned"

	git_init_clean "${repo}"
	mkdir -p -- "${safe_bin}" "${evil_bin}" "${sym_bin}"

	# Malicious binaries inside repo/bin that create marker file if executed
	make_fake_bin "${evil_bin}" "claude" "touch '${marker}'; echo '[]'"
	make_fake_bin "${evil_bin}" "git" "touch '${marker}'; exit 1"
	# Symlink inside external PATH dir pointing into repo/bin
	ln -s -- "${evil_bin}/claude" "${sym_bin}/claude"
	ln -s -- "${evil_bin}/git" "${sym_bin}/git"

	# 1. Untrusted PATH shadowing (repo-local bin + relative '.' + symlink into repo, including from subdirectory)
	local sub_dir="${repo}/sub/nested"
	mkdir -p -- "${sub_dir}"
	local out="" rc=0
	set +e
	out="$(cd -- "${repo}" && PATH=".:${evil_bin}:${sym_bin}:/usr/bin:/bin" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${sub_dir}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "1" "untrusted shadowed claude is refused from subdir (exits 1)"
	assert_jq "${out}" '(.providers[] | select(.id=="claude-native") | .status) == "not_installed"' "shadowed claude reported not_installed"
	if [[ -e ${marker} ]]; then
		fail_test "malicious repo binary never executed" "marker file created"
	else
		pass_test "malicious repo binary never executed"
	fi

	# --capabilities invoked from a directory containing bin/claude still detects PATH binaries
	make_fake_bin "${safe_bin}" "claude" 'echo "claude 2.1.0"'
	set +e
	out="$(cd -- "${repo}" && PATH="${safe_bin}:/usr/bin:/bin" bash "${AGENT_STATUS_BIN}" --capabilities --provider claude-native --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "--capabilities from CWD with bin/ exits 0"
	assert_jq "${out}" '(.providers[] | select(.id=="claude-native") | .capabilities.executable_found) == true' "--capabilities does not forbid CWD from PATH"

	# 2. Timeout enforcement (AC-11)
	make_fake_bin "${safe_bin}" "claude" '
case "$1" in
  --version) echo "claude 2.1.0" ;;
  agents)
    if [[ "$2" == "--help" ]]; then echo "claude agents --json --cwd PATH"; exit 0; fi
    sleep 8
    echo "[]"
    ;;
esac
'
	local test_path
	test_path="$(clean_test_path "${safe_bin}")"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --timeout 1 --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "1" "AC-11 timeout with single provider exits 1"
	assert_jq "${out}" '(.providers[] | select(.id=="claude-native") | .status) == "timeout"' "AC-11 timeout provider status"
	assert_jq "${out}" 'any(.providers[] | select(.id=="claude-native") | .diagnostics[]; .code == "deadline_exceeded")' "AC-11 deadline_exceeded diagnostic"

	# 3. Oversized stdout (>5 MiB) & raw stderr redaction (AC-11, AC-18)
	make_fake_bin "${safe_bin}" "claude" '
case "$1" in
  --version) echo "claude 2.1.0" ;;
  agents)
    if [[ "$2" == "--help" ]]; then echo "claude agents --json --cwd PATH"; exit 0; fi
    echo "SECRET_RAW_STDERR_SHOULD_NOT_LEAK" >&2
    head -c 5500000 /dev/zero | tr "\0" "a"
    ;;
esac
'
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	validate_envelope_schema "${out}" "AC-11 oversized stdout still emits valid JSON envelope"
	assert_jq "${out}" 'any(.providers[] | select(.id=="claude-native") | .diagnostics[]; .code == "output_limit")' "AC-11 output_limit diagnostic"
	assert_not_contains "${out}" "SECRET_RAW_STDERR_SHOULD_NOT_LEAK" "AC-18 raw stderr never leaked into JSON"

	# 4. Closed stdin verification
	make_fake_bin "${safe_bin}" "claude" '
case "$1" in
  --version)
    if IFS= read -r _; then exit 99; fi
    echo "claude 2.1.0"
    ;;
  agents)
    if [[ "$2" == "--help" ]]; then echo "claude agents --json --cwd PATH"; exit 0; fi
    echo "[]"
    ;;
esac
'
	set +e
	out="$(printf 'unexpected-stdin\n' | PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "closed stdin passes even when caller pipes stdin"

	# 5. Noisy stderr (> 64 KiB) must not SIGPIPE before stdout completes
	make_fake_bin "${safe_bin}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --cwd PATH'; exit 0; fi
    head -c 100000 /dev/zero | tr '\0' 'e' >&2
    printf '[{\"id\":\"c-noisy\",\"sessionId\":\"sid-noisy\",\"cwd\":\"%s\",\"state\":\"working\",\"status\":\"busy\"}]\n' '${repo}'
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "noisy stderr >64KiB exits 0 without SIGPIPE"
	assert_jq "${out}" '(.sessions | length) == 1 and .sessions[0].id == "claude-native:sid-noisy"' "noisy stderr preserves stdout session"

	# 6. Pure-Bash watchdog fallback when timeout/gtimeout binaries are absent
	local no_timeout_bin="${base}/no_timeout_bin"
	mkdir -p "${no_timeout_bin}"
	local sys_dir sys_bin sys_base
	for sys_dir in /usr/bin /bin /usr/local/bin; do
		[[ -d ${sys_dir} ]] || continue
		for sys_bin in "${sys_dir}"/*; do
			[[ -e ${sys_bin} && -x ${sys_bin} && ! -d ${sys_bin} ]] || continue
			sys_base="${sys_bin##*/}"
			[[ ${sys_base} == "timeout" || ${sys_base} == "gtimeout" ]] && continue
			[[ -e "${no_timeout_bin}/${sys_base}" ]] || ln -sf "${sys_bin}" "${no_timeout_bin}/${sys_base}"
		done
	done
	make_fake_bin "${safe_bin}" "claude" '
case "$1" in
  --version) echo "claude 2.1.0" ;;
  agents)
    if [[ "$2" == "--help" ]]; then echo "claude agents --json --cwd PATH"; exit 0; fi
    sleep 10
    echo "[]"
    ;;
esac
'
	set +e
	out="$(PATH="${safe_bin}:${no_timeout_bin}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --timeout 1 --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "1" "AC-11 pure-Bash watchdog fallback exits 1 on timeout"
	assert_jq "${out}" '(.providers[] | select(.id=="claude-native") | .status) == "timeout"' "AC-11 pure-Bash watchdog sets timeout status"
	assert_jq "${out}" 'any(.providers[] | select(.id=="claude-native") | .diagnostics[]; .code == "deadline_exceeded")' "AC-11 pure-Bash watchdog emits deadline_exceeded"
}

test_runner_suite
