# shellcheck shell=bash
# Conservative identity merging, dimension precedence, conflict detection,
# sorting, coverage calculation, and exit code selection (via jq).

build_capabilities_envelope() {
	local started_at="$1"
	local observed_at="$2"
	local scope="$3"
	local selected_json="$4"
	local providers_file="$5"

	jq -cn \
		--arg started_at "${started_at}" \
		--arg observed_at "${observed_at}" \
		--arg scope "${scope}" \
		--argjson selected "${selected_json}" \
		--slurpfile providers "${providers_file}" '
		{
			schema_version: "1.0",
			query: {
				scope: $scope,
				include_finished: false,
				needs_attention: false,
				providers: $selected,
				session: null
			},
			started_at: $started_at,
			observed_at: $observed_at,
			coverage: "partial",
			providers: ($providers | sort_by(.id)),
			sessions: [],
			diagnostics: []
		}
	'
}

build_error_envelope() {
	local started_at="$1"
	local observed_at="$2"
	local scope="$3"
	local include_finished="$4"
	local needs_attention="$5"
	local selected_json="$6"
	local session_id="$7"
	local coverage="$8"
	local providers_file="$9"
	local diags_json="${10}"

	local sess_json="null"
	[[ -n ${session_id} ]] && sess_json="$(jq -cn --arg s "${session_id}" '$s')"

	jq -cn \
		--arg started_at "${started_at}" \
		--arg observed_at "${observed_at}" \
		--arg scope "${scope}" \
		--argjson inc "${include_finished}" \
		--argjson attn "${needs_attention}" \
		--argjson selected "${selected_json}" \
		--argjson session "${sess_json}" \
		--arg coverage "${coverage}" \
		--slurpfile providers "${providers_file}" \
		--argjson diags "${diags_json}" '
		{
			schema_version: "1.0",
			query: {
				scope: $scope,
				include_finished: $inc,
				needs_attention: $attn,
				providers: $selected,
				session: $session
			},
			started_at: $started_at,
			observed_at: $observed_at,
			coverage: $coverage,
			providers: ($providers | sort_by(.id)),
			sessions: [],
			diagnostics: $diags
		}
	'
}

build_final_envelope() {
	local started_at="$1"
	local observed_at="$2"
	local scope="$3"
	local include_finished="$4"
	local needs_attention="$5"
	local selected_json="$6"
	local session_id="$7"
	local providers_file="$8"
	local obs_file="$9"
	local global_diags_file="${10}"
	local scope_truncated="${11:-0}"

	local sess_json="null"
	[[ -n ${session_id} ]] && sess_json="$(jq -cn --arg s "${session_id}" '$s')"

	jq -cn \
		--arg started_at "${started_at}" \
		--arg observed_at "${observed_at}" \
		--arg scope "${scope}" \
		--argjson inc "${include_finished}" \
		--argjson attn "${needs_attention}" \
		--argjson selected "${selected_json}" \
		--argjson session "${sess_json}" \
		--argjson scope_truncated "${scope_truncated}" \
		--slurpfile providers "${providers_file}" \
		--slurpfile obs "${obs_file}" \
		--slurpfile gdiags "${global_diags_file}" '

		def attention_rank($s):
			if $s == "waiting_for_approval" then 0
			elif $s == "waiting_for_input" then 1
			elif $s == "blocked" then 2
			elif $s == "error" then 3
			elif $s == "running" then 4
			elif $s == "idle" then 5
			elif $s == "stopped" then 6
			else 7 end;

		def freshness_rank($f):
			if $f == "current" then 3
			elif $f == "unknown" then 2
			else 1 end;

		def confidence_rank($c):
			if $c == "high" then 3
			elif $c == "medium" then 2
			elif $c == "low" then 1
			else 0 end;

		def rec_dim_ev($rec; $dim):
			[$rec.evidence[] | select(.dimension == $dim)];

		def rec_freshness($rec; $dim):
			(rec_dim_ev($rec; $dim)) as $evs |
			if ($evs | length) == 0 then 2
			elif any($evs[]; .freshness == "current") then 3
			elif all($evs[]; .freshness == "stale") then 1
			else 2 end;

		def rec_authority($rec; $dim):
			(rec_dim_ev($rec; $dim)) as $evs |
			if ($evs | length) == 0 then 0
			else ([$evs[] | confidence_rank(.confidence)] | max)
			end;

		def resolve_dim($grp; $dim; get_val):
			[
				$grp[] | . as $r | ($r | get_val) as $v |
				select($v != "unknown" and $v != null) |
				{
					val: $v,
					rec: $r,
					fr: rec_freshness($r; $dim),
					auth: rec_authority($r; $dim)
				}
			] as $cands |
			if ($cands | length) == 0 then
				{value: "unknown", conflict: false, winner: ($grp[0])}
			else
				([$cands[] | .fr] | max) as $max_fr |
				[$cands[] | select(.fr == $max_fr)] as $fr_cands |
				([$fr_cands[] | .auth] | max) as $max_auth |
				[$fr_cands[] | select(.auth == $max_auth)] as $top |
				([$top[] | .val] | unique) as $vals |
				if ($vals | length) > 1 then
					{value: "unknown", conflict: true, winner: ($top[0].rec)}
				else
					{value: $vals[0], conflict: false, winner: ($top[0].rec)}
				end
			end;

		def merge_key($rec; $idx):
			([$rec.identities[] | select(.kind == "session_id")] | first // null) as $sid |
			if $sid != null then
				"sid:\($sid.provider):\($sid.namespace):\($sid.id)"
			elif $rec.selectable and ($rec.id != null) then
				"uniq:\($rec.id)"
			else
				"unsel:\($idx)"
			end;

		def merge_group($grp):
			if ($grp | length) == 1 then
				$grp[0]
			else
				(resolve_dim($grp; "session_status"; .session_status)) as $sd |
				(resolve_dim($grp; "process_status"; .process_status)) as $pd |
				(resolve_dim($grp; "execution_outcome"; .execution.outcome)) as $ed |
				(
					[$grp[] | select((.id // "") | startswith("claude-native:") or startswith("codex-native:")) | .id]
					+ [$grp[] | select(.id != null) | .id]
					| first // null
				) as $canon_id |
				([$grp[] | .identities[]] | unique_by(.provider + ":" + .kind + ":" + .id)) as $idents |
				([$grp[] | .evidence[]]) as $all_ev |
				([$grp[] | .diagnostics[]]) as $base_diags |
				(
					$base_diags
					+ (if $sd.conflict then [{code: "conflicting_evidence", message: "Contradictory current authoritative session_status claims resolved to unknown.", provider: null}] else [] end)
					+ (if $pd.conflict then [{code: "conflicting_evidence", message: "Contradictory current authoritative process_status claims resolved to unknown.", provider: null}] else [] end)
					+ (if $ed.conflict then [{code: "conflicting_evidence", message: "Contradictory current authoritative execution_outcome claims resolved to unknown.", provider: null}] else [] end)
					| unique_by(.code + ":" + (.provider // "") + ":" + .message)
				) as $final_diags |
				([$grp[] | select(.task.id != null or .task.status != "unknown") | .task] | first // {id: null, status: "unknown"}) as $task |
				([$grp[] | select(.execution.id != null) | .execution.id] | first // null) as $exec_id |
				([$grp[] | select(.started_at != null) | .started_at] | sort | first // null) as $started |
				([$grp[] | .observed_at] | sort | last) as $obs_ts |
				(if $sd.value == "unknown" then null else ($sd.winner.waiting_reason // null) end) as $wait |
				{
					id: $canon_id,
					selectable: ($canon_id != null),
					agent: ($sd.winner.agent // $grp[0].agent),
					identities: $idents,
					execution_host: $grp[0].execution_host,
					workspace: $sd.winner.workspace,
					session_status: $sd.value,
					process_status: $pd.value,
					execution: {id: $exec_id, outcome: $ed.value},
					task: $task,
					deliverable_status: "unknown",
					waiting_reason: $wait,
					started_at: $started,
					observed_at: $obs_ts,
					last_activity_at: null,
					evidence: $all_ev,
					diagnostics: $final_diags
				}
			end;

		# Group observations
		([range(0; ($obs | length)) as $i | ($obs[$i] + {_mkey: merge_key($obs[$i]; $i)})]) as $keyed |
		($keyed | group_by(._mkey) | map(map(del(._mkey)) | merge_group(.))) as $merged |

		# Detect cross-provider ambiguity on same workspace & agent without shared session_id
		# (index-aware so unselectable records with id == null are also evaluated).
		(
			[range(0; ($merged | length)) as $i |
				$merged[$i] as $s |
				([range(0; ($merged | length)) as $j |
					select($j != $i) |
					$merged[$j] |
					select(
						($s.id == null or .id == null or .id != $s.id) and
						(.agent == $s.agent) and
						(.workspace.relationship == $s.workspace.relationship) and
						(.workspace.relative_path == $s.workspace.relative_path) and
						(.workspace.relationship != "all_local") and
						(([.identities[].provider] | unique) != ([$s.identities[].provider] | unique))
					)
				] | length > 0) as $ambig |
				if $ambig then
					$s
					| .diagnostics += [{code: "identity_ambiguous", message: "Multiple provider observations share workspace and agent without a proven common session ID.", provider: null}]
					| .diagnostics |= unique_by(.code + ":" + (.provider // "") + ":" + .message)
				else $s end
			]
		) as $with_ambig |

		# Deterministic sorting and global 1000-record query cap
		($with_ambig | sort_by([attention_rank(.session_status), .agent, (.id // "~")])) as $sorted_all |
		(($sorted_all | length) > 1000) as $global_rec_truncated |
		(if $global_rec_truncated then $sorted_all[:1000] else $sorted_all end) as $sorted |

		# Apply --session exact match or --needs-attention filter
		(
			if $session != null then
				[
					$sorted[] | select(
						.id == $session or
						any(.identities[]; .kind != "unselectable" and ("\(.provider):\(.id)" == $session or .id == $session))
					)
				]
			elif $attn then
				[
					$sorted[] | select(
						.session_status == "waiting_for_approval" or
						.session_status == "waiting_for_input" or
						.session_status == "blocked" or
						.session_status == "error"
					)
				]
			else
				$sorted
			end
		) as $filtered |

		# Compute provider & overall coverage
		($providers | sort_by(.id)) as $sorted_providers |
		([$sorted_providers[] | select(.status != "not_selected")]) as $sel_providers |
		([$sel_providers[] | select(.status == "ok" or .status == "partial")]) as $usable |

		(
			if ($usable | length) == 0 then "unavailable"
			elif ($scope_truncated == 0) and ($global_rec_truncated | not) and all($sel_providers[]; .status == "ok" and .exhaustive == true) then "complete"
			else "partial"
			end
		) as $coverage |

		(
			$gdiags
			+ (if $global_rec_truncated then [{code: "output_limit", message: "Total merged sessions exceeded 1,000-record query cap.", provider: null}] else [] end)
			+ (
				if $session != null and ($usable | length) > 0 and ($filtered | length) == 0 then
					[{code: "session_not_observed", message: "Requested session selector was not observed in usable coverage.", provider: null}]
				elif $session != null and ($usable | length) > 0 and ($filtered | length) > 1 then
					[{code: "identity_ambiguous", message: "Requested session selector matched multiple distinct sessions.", provider: null}]
				else []
				end
			)
		) as $final_gdiags |

		(
			if $session != null and ($usable | length) > 0 and ($filtered | length) != 1 then
				[]
			else
				$filtered
			end
		) as $final_sessions |

		{
			schema_version: "1.0",
			query: {
				scope: $scope,
				include_finished: $inc,
				needs_attention: $attn,
				providers: $selected,
				session: $session
			},
			started_at: $started_at,
			observed_at: $observed_at,
			coverage: $coverage,
			providers: $sorted_providers,
			sessions: $final_sessions,
			diagnostics: ($final_gdiags | unique_by(.code + ":" + (.provider // "") + ":" + .message))
		}
	'
}

determine_exit_code() {
	local envelope_json="$1"
	local session_id="$2"

	local usable_count session_count
	usable_count="$(jq -r '[.providers[] | select(.status == "ok" or .status == "partial")] | length' <<<"${envelope_json}")"
	if [[ ${usable_count} -eq 0 ]]; then
		printf '1'
		return 0
	fi
	if [[ -n ${session_id} ]]; then
		session_count="$(jq -r '.sessions | length' <<<"${envelope_json}")"
		if [[ ${session_count} -ne 1 ]]; then
			printf '3'
			return 0
		fi
	fi
	printf '0'
}
