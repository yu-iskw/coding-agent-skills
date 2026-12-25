# Ledger and snapshot map

## Snapshot map

Snapshots live in `docs/research/help/`. Six are enforced: `scripts/check_skills.py` fails when a flag cited by a skill is missing from its snapshot. fx and dsh are snapshot-only until promoted (see below).

| Skill                | Binary    | Snapshot                  | Captured commands                                                |
| :------------------- | :-------- | :------------------------ | :--------------------------------------------------------------- |
| claude-code-cli      | `claude`  | `claude-code.txt`         | `claude --version`; `claude --help`; `claude auth status --help` |
| codex-cli            | `codex`   | `codex.txt`               | `codex --version`; `codex --help`; `codex exec --help`           |
| cursor-agent-cli     | `agent`   | `cursor.txt`              | `agent --version`; `agent --help`                                |
| copilot-cli          | `copilot` | `copilot.txt`             | `copilot --version`; `copilot --help`                            |
| antigravity-cli      | `agy`     | `antigravity.txt`         | `agy --version`; `agy --help`                                    |
| pi-agent-cli         | `pi`      | `pi.txt`                  | `pi --version`; `pi --help`; `pi auth --help`                    |
| fx-agent-cli         | `fx`      | `fx.txt` (snapshot-only)  | `fx --version`; `fx --help`                                      |
| deepseek-harness-cli | `dsh`     | `dsh.txt` (snapshot-only) | `dsh --version`; `dsh --help` (launcher help only)               |

The enforced capture commands are the `SNAPSHOTS` table in `scripts/check_skills.py`. The fx/dsh loop is in `docker/agent-tools/capture-help.sh`.

## Ledger format

`docs/research/skill-verification.md` has one row per skill with six columns: `Skill`, `Binary`, `Version verified`, `Verified against`, `Checked`, `Status`. `scripts/check_skills.py` parses the table, so keep the column count and one row per skill under `skills/`.

Status values:

- `no-drift`: claims confirmed against the captured binary help.
- `drift-fixed`: claims corrected during this pass.
- `docs-only`: recorded in `Version verified` when no binary snapshot exists. Never upgrade such a row to binary-verified without a captured snapshot.

## Date coupling

The checker requires each snapshot's `# Captured:` date to equal the ledger `Checked` date. The Makefile passes the host timezone into the container, but the refresh and the ledger edit still need to happen on the same local day. Rows older than 90 days warn; `--strict` fails.

## Pin sources

What "latest" means for the image is split across three places:

- `docker/agent-tools/mise.toml`: requests. Stable tools use `latest` with `[settings] minimum_release_age = "7d"`, so resolution skips releases younger than 7 days. dsh stays pinned to an exact pre-release because it has no stable release.
- `docker/agent-tools/mise.lock` (plus `.mise/locks/` for dsh's npm dependencies): the exact resolved versions and checksums per platform. Bump with `mise lock --bump --minimum-release-age 7d` from `docker/agent-tools/` using a host mise.
- `docker/agent-tools/Dockerfile` ARGs: mise, fx, and cursor-agent, which have no usable mise registry entry. Each carries a pinned SHA-256. When bumping, take fx hashes from the `releases.fx.sh` sidecars, cursor hashes from the `downloads.cursor.com` `.sha256` files, and mise hashes from the GitHub release asset digests.

## Promoting fx or dsh to enforced snapshots

Add an entry to `SNAPSHOTS` in `scripts/check_skills.py` and record the captured version in the ledger. Only promote when the captured help covers the flags the skill cites; fx subcommand help (for example `fx ask --help`) and the dsh headless profile help (`dsh --profile headless --help`) are not captured yet.
