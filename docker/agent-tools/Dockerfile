# Maintainer-only image that installs pinned coding-agent CLIs so help snapshots can be
# refreshed without touching the host. Not referenced by plugin manifests or shipped to users.
# Tool versions use a 7-day cooldown: the newest stable release at least 7 days old.
FROM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09

SHELL ["/bin/bash", "-eo", "pipefail", "-c"]

ARG TARGETARCH
# mise bootstrap: newest release at least 7 days old when pinned (2026-12-17).
# Digests are from the GitHub release assets for v2026.12.11.
ARG MISE_VERSION=2026.12.11
ARG MISE_SHA256_X64=5096d3136955bbb50a224aae8eb98672f2063600883ecde30a6e707215745b11
ARG MISE_SHA256_ARM64=c24e812a8f39eddf46f8587f4713e9cff0cbde0803227f68d7928bf0f6267235
# fx has no mise registry entry. v0.0.21 (2026-12-18) was under 7 days old when
# pinned, so v0.0.20. Digests are the published releases.fx.sh sidecars.
ARG FX_VERSION=v0.0.20
ARG FX_SHA256_X86_64=20bd61ac3d0558344d540f114d05088fc9f9f4cfeacfed394e785c9ac5af684a
ARG FX_SHA256_AARCH64=cbe0e41a57e031d841f333a83ca18acc3dd0a33943ecbe91a428420a6adb72c8
# Cursor build dated 2026-12-15, already over 7 days old when pinned.
# Digests are pinned here in the repo, not fetched from the download host.
ARG CURSOR_VERSION=2026.12.15-99da7c2
ARG CURSOR_SHA256_X64=af67770ce88e20bd9271acf9f72f2b734aa8a1b4d2d3b557691358ced1c46343
ARG CURSOR_SHA256_ARM64=9a0046ecf1269b3f58e2254ac2329f2694e40c6ecc1829434597f0bf8bf37c3c

ENV DEBIAN_FRONTEND=noninteractive \
    MISE_DATA_DIR=/opt/mise \
    MISE_GLOBAL_CONFIG_FILE=/opt/agent-tools/mise.toml \
    MISE_YES=1 \
    PATH=/opt/mise/shims:/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin \
    FX_AUTO_UPGRADE=0

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git libatomic1 python3 xz-utils \
 && rm -rf /var/lib/apt/lists/*

# mise release assets use x64 where Docker uses amd64. arm64 is unchanged.
RUN mise_arch="${TARGETARCH/amd64/x64}" \
 && case "$TARGETARCH" in amd64) mise_sha="$MISE_SHA256_X64" ;; arm64) mise_sha="$MISE_SHA256_ARM64" ;; *) echo "unsupported arch: $TARGETARCH" >&2; exit 1 ;; esac \
 && curl -fsSL --proto '=https' -o /tmp/mise "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/mise-v${MISE_VERSION}-linux-${mise_arch}" \
 && echo "${mise_sha}  /tmp/mise" | sha256sum -c - \
 && install -m 0755 /tmp/mise /usr/local/bin/mise \
 && rm -f /tmp/mise

# Locked install: mise.toml requests resolved through mise.lock (7-day cooldown).
# Host lockfiles may be mode 0600, which the runtime user (uid 10001) cannot read.
COPY mise.toml mise.lock /opt/agent-tools/
COPY .mise /opt/agent-tools/.mise
RUN chmod -R a+rX /opt/agent-tools \
 && MISE_LOCKED=1 mise install

# fx: pinned release tarball, verified against the pinned digest above.
RUN fx_arch="${TARGETARCH/amd64/x86_64}" \
 && fx_arch="${fx_arch/arm64/aarch64}" \
 && case "$TARGETARCH" in amd64) fx_sha="$FX_SHA256_X86_64" ;; arm64) fx_sha="$FX_SHA256_AARCH64" ;; *) echo "unsupported arch: $TARGETARCH" >&2; exit 1 ;; esac \
 && curl -fsSL --proto '=https' -o /tmp/fx.tgz "https://releases.fx.sh/${FX_VERSION}/fx-linux-${fx_arch}.tar.gz" \
 && echo "${fx_sha}  /tmp/fx.tgz" | sha256sum -c - \
 && mkdir -p /tmp/fx \
 && tar -xzf /tmp/fx.tgz -C /tmp/fx \
 && install -m 0755 /tmp/fx/fx /usr/local/bin/fx \
 && rm -rf /tmp/fx /tmp/fx.tgz

# cursor-agent: pinned tarball, verified against the pinned digest above.
RUN case "$TARGETARCH" in amd64) cursor_arch=x64; cursor_sha="$CURSOR_SHA256_X64" ;; arm64) cursor_arch=arm64; cursor_sha="$CURSOR_SHA256_ARM64" ;; *) echo "unsupported arch: $TARGETARCH" >&2; exit 1 ;; esac \
 && base="https://downloads.cursor.com/lab/${CURSOR_VERSION}/linux/${cursor_arch}/agent-cli-package.tar.gz" \
 && curl -fsSL --proto '=https' --max-redirs 0 -o /tmp/cursor.tgz "$base" \
 && echo "${cursor_sha}  /tmp/cursor.tgz" | sha256sum -c - \
 && mkdir -p /opt/cursor-agent \
 && tar --strip-components=1 -xzf /tmp/cursor.tgz -C /opt/cursor-agent \
 && ln -s /opt/cursor-agent/cursor-agent /usr/local/bin/agent \
 && rm -f /tmp/cursor.tgz

RUN useradd --uid 10001 --no-create-home runner

# Runtime: no network, no credentials. Writes go only to /tmp (tmpfs) and docs/research/help.
COPY capture-help.sh /opt/agent-tools/capture-help.sh
ENV HOME=/tmp/home
USER 10001:10001
WORKDIR /work
ENTRYPOINT ["bash", "/opt/agent-tools/capture-help.sh"]
