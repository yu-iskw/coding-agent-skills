.PHONY: lint
lint:
	trunk check -a -y

.PHONY: format
format:
	trunk fmt -a

# Validate all agent skills under skills/ (including nested dirs).
.PHONY: validate
validate:
	bash ./scripts/validate_agent_skills.sh
	python3 ./scripts/check_skills.py

# Offline drift check: verification ledger freshness, links, cited flags vs help snapshots.
.PHONY: check-skills
check-skills:
	python3 ./scripts/check_skills.py

# Maintainer-only: refresh CLI help snapshots in a pinned container with no network.
# Not shipped to plugin users. /tmp needs exec so Copilot can load its native addon.
AGENT_TOOLS_IMAGE ?= coding-agent-tools:local

.PHONY: agent-tools-image
agent-tools-image:
	docker build -t $(AGENT_TOOLS_IMAGE) docker/agent-tools

.PHONY: agent-tools-help
agent-tools-help: agent-tools-image
	docker run --rm --pull=never --network none --read-only --tmpfs /tmp:exec \
		-e TZ="$(shell date +%Z)" \
		--cap-drop ALL --security-opt no-new-privileges \
		-v "$(CURDIR):/work:ro" \
		-v "$(CURDIR)/docs/research/help:/work/docs/research/help" \
		$(AGENT_TOOLS_IMAGE)
