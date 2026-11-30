# shellcheck shell=bash
# Output renderer for JSON and sanitized human-readable text formats.

render_output() {
	local format="$1"
	local envelope_json="$2"

	if [[ ${format} == "json" ]]; then
		jq '.' <<<"${envelope_json}"
		return 0
	fi

	jq -r '
		'"${AGENT_STATUS_JQ_HELPERS}"'
		def esc: sanitize;

		"Scope: \(.query.scope | esc) | Coverage: \(.coverage | esc) | Observed: \(.observed_at | esc)",
		"Providers:",
		(.providers[] | "  - \(.id | esc): \(.status | esc)" + (if .version != null then " (\(.version | esc))" else "" end) + (if (.diagnostics | length) > 0 then " [\(.diagnostics | map(.code | esc) | join(", "))]" else "" end)),
		(if (.sessions | length) == 0 then
			"Sessions: 0 (no matching sessions observed in current coverage)"
		 else
			"Sessions (\(.sessions | length)):",
			(.sessions[] |
				"  - \((.id // "unselectable") | esc) [\(.agent | esc)] status=\(.session_status | esc) proc=\(.process_status | esc) exec=\(.execution.outcome | esc) task=\(.task.status | esc) deliv=\(.deliverable_status | esc) ws=\(.workspace.relationship | esc):\((.workspace.relative_path // "-") | esc)"
				+ (if .workspace.branch != null then " branch=\(.workspace.branch | esc)" else "" end)
				+ (if .waiting_reason != null then " waiting=\(.waiting_reason | esc)" else "" end)
				+ (if (.diagnostics | length) > 0 then " diags=[\(.diagnostics | map(.code | esc) | join(", "))]" else "" end)
			)
		 end),
		(if (.diagnostics | length) > 0 then
			"Diagnostics:",
			(.diagnostics[] | "  - [\(.code | esc)] \(.message | esc)")
		 else empty end)
	' <<<"${envelope_json}"
}
