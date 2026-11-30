# shellcheck shell=bash
# Scope tests: git repo, linked worktree (with spaces & symlink), detached HEAD,
# missing worktree, sibling clone exclusion, nested independent repo, workspace containment.
# shellcheck disable=SC2016

test_scope_suite() {
	local base
	base="$(make_test_dir)"
	local repo="${base}/main repo"
	local wt_space="${base}/wt with space"
	local wt_link="${base}/wt-symlink"
	local wt_missing="${base}/wt-deleted"
	local sibling="${base}/main repo-other"
	local nested="${repo}/nested-sub"
	local non_git="${base}/plain-dir"

	git_init_clean "${repo}"
	git -C "${repo}" remote add origin "https://example.com/org/proj.git"
	git -C "${repo}" worktree add -q -b feat/wt-space "${wt_space}"
	ln -s -- "${wt_space}" "${wt_link}"

	# Detached HEAD worktree
	local wt_detached="${base}/wt-detached"
	git -C "${repo}" worktree add -q --detach "${wt_detached}"

	# Missing worktree directory (deleted after creation)
	git -C "${repo}" worktree add -q -b feat/missing "${wt_missing}"
	rm -rf -- "${wt_missing}"

	# Sibling independent clone sharing the same remote URL
	git_init_clean "${sibling}"
	git -C "${sibling}" remote add origin "https://example.com/org/proj.git"

	# Nested independent git repo inside main repo
	git_init_clean "${nested}"

	# Linked worktree nested inside repo (.claude/worktrees/feat-nested)
	local wt_nested_wt="${repo}/.claude/worktrees/feat-nested"
	mkdir -p -- "${repo}/.claude/worktrees"
	git -C "${repo}" worktree add -q -b feat/nested-wt "${wt_nested_wt}"

	# Non-git directory
	mkdir -p -- "${non_git}" "${base}/plain-dir-sibling"

	local bin_dir
	bin_dir="${base}/fake-bin"
	make_fake_bin "${bin_dir}" "claude" '
case "$1" in
  --version) echo "claude 2.1.0" ;;
  agents)
    if [[ "$2" == "--help" ]]; then
      echo "Usage: claude agents --json --all --cwd PATH"
      exit 0
    fi
    cwd_arg=""
    while [[ $# -gt 0 ]]; do
      if [[ "$1" == "--cwd" ]]; then cwd_arg="$2"; shift 2; else shift; fi
    done
    jq -cn --arg r "'"${repo}"'" --arg w "'"${wt_link}"'" --arg d "'"${wt_detached}"'" --arg sib "'"${sibling}"'" --arg nest "'"${nested}"'" --arg cur "$cwd_arg" '\''
      [
        {id:"s-root", sessionId:"sid-root", cwd:$r, state:"working", status:"busy"},
        {id:"s-wt", sessionId:"sid-wt", cwd:$w, state:"working", status:"busy"},
        {id:"s-det", sessionId:"sid-det", cwd:$d, state:"blocked", waitingFor:"input needed"},
        {id:"s-sib", sessionId:"sid-sib", cwd:$sib, state:"working", status:"busy"},
        {id:"s-nest", sessionId:"sid-nest", cwd:$nest, state:"working", status:"busy"},
        {id:"s-nopath", sessionId:"sid-nopath", state:"working", status:"busy"}
      ] | map(select(.cwd == null or .cwd == $cur or ($cur == "'"${wt_space}"'" and .cwd == $w)))
    '\''
    ;;
esac
'

	local test_path
	test_path="$(clean_test_path "${bin_dir}")"

	# AC-07: repo scope includes main repo, linked worktree (via symlink + space), detached HEAD; excludes sibling & nested & pathless
	local out="" rc=0
	set +e
	out="$(PATH="${test_path}" GIT_DIR="${sibling}/.git" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-07 repo scope exits 0 even with GIT_DIR override"
	validate_envelope_schema "${out}" "AC-07 envelope schema valid"
	assert_jq "${out}" '([.sessions[].id] | sort) == ["claude-native:sid-det", "claude-native:sid-root", "claude-native:sid-wt"]' "AC-07 includes authorized worktrees and excludes sibling/nested/pathless"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sid-wt") | .workspace.relationship) == "linked_worktree"' "AC-07 linked worktree relationship"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sid-det") | .workspace.branch) == null' "AC-07 detached HEAD branch is null"

	# AC-08: non-git directory fails in repo scope with exit 2 and scope_unresolved
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${non_git}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "2" "AC-08 non-git dir fails repo scope with exit 2"
	validate_envelope_schema "${out}" "AC-08 scope error JSON valid"
	assert_jq "${out}" '.diagnostics[0].code == "scope_unresolved"' "AC-08 emits scope_unresolved diagnostic"

	# Workspace containment rejects sibling prefix collision (/plain-dir vs /plain-dir-sibling)
	make_fake_bin "${bin_dir}" "claude" '
case "$1" in
  --version) echo "claude 2.1.0" ;;
  agents)
    if [[ "$2" == "--help" ]]; then echo "claude agents --json --cwd PATH"; exit 0; fi
    jq -cn --arg ok "'"${non_git}/sub"'" --arg bad "'"${base}/plain-dir-sibling"'" '\''
      [
        {id:"ws-ok", sessionId:"sid-ws-ok", cwd:$ok, state:"working", status:"busy"},
        {id:"ws-bad", sessionId:"sid-ws-bad", cwd:$bad, state:"working", status:"busy"}
      ]
    '\''
    ;;
esac
'
	mkdir -p -- "${non_git}/sub"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope workspace --cwd "${non_git}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "workspace scope exits 0"
	assert_jq "${out}" '([.sessions[].id]) == ["claude-native:sid-ws-ok"]' "workspace mode rejects sibling prefix collision"
	assert_jq "${out}" '.sessions[0].workspace.relationship == "subdirectory" and .sessions[0].workspace.relative_path == "sub"' "workspace subdirectory relative path"

	# AC-09: all-local scope works across repos without leaking unrelated relative paths
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope all-local --cwd "${non_git}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "AC-09 all-local exits 0"
	assert_jq "${out}" '(.sessions | length) == 2' "AC-09 returns both local sessions in all-local"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sid-ws-bad") | .workspace.relative_path) == null' "AC-09 does not expose unrelated directory relative_path"

	# Nested linked worktree (.claude/worktrees/feat-nested) classified as linked_worktree, not subdirectory
	make_fake_bin "${bin_dir}" "claude" "
case \"\$1\" in
  --version) echo 'claude 2.1.0' ;;
  agents)
    if [[ \"\$2\" == '--help' ]]; then echo 'claude agents --json --cwd PATH'; exit 0; fi
    cwd_arg=''
    while [[ \$# -gt 0 ]]; do
      if [[ \"\$1\" == '--cwd' ]]; then cwd_arg=\"\$2\"; shift 2; else shift; fi
    done
    if [[ \"\$cwd_arg\" == '${wt_nested_wt}' ]]; then
      jq -cn --arg w '${wt_nested_wt}' '[{id:\"nw1\", sessionId:\"sid-nested-wt\", cwd:\$w, state:\"working\", status:\"busy\"}]'
    else
      echo '[]'
    fi
    ;;
esac
"
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope repo --cwd "${repo}" --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "nested linked worktree exits 0"
	assert_jq "${out}" '(.sessions[] | select(.id=="claude-native:sid-nested-wt") | (.workspace.relationship=="linked_worktree" and .workspace.relative_path=="." and .workspace.branch=="feat/nested-wt"))' "nested linked worktree classified as linked_worktree"

	# --cwd / does not block PATH executables in all-local mode
	set +e
	out="$(PATH="${test_path}" bash "${AGENT_STATUS_BIN}" --provider claude-native --scope all-local --cwd / --format json)"
	rc=$?
	set -e
	assert_eq "${rc}" "0" "all-local with --cwd / succeeds without blocking PATH"
}

test_scope_suite
