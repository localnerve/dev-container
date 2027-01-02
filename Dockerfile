# =============================================================================
# Version pins — update defaults only here, see env, compose for current versions
# =============================================================================
ARG GCM_VERSION=3.1.0
ARG GCP_VERSION=1.0.129
ARG BAO_VERSION=2.7.4

ARG NODE_VERSIONS="22 24"
ARG NODE_DEFAULT=24
ARG NVM_VERSION=0.42.0

ARG GO_VERSIONS="1.27.4"
ARG GO_DEFAULT=1.27.4
ARG GOENV_VERSION=3.2.4

ARG RUSTUP_VERSION=1.29.3
ARG WASM_PACK_VERSION=0.15.2

# GCM cache timeout in seconds (default: 30 days)
ARG GCM_CACHE_TIMEOUT=2592000

# Build time only vars as args
ARG CURL_OPTS="-fsSL --retry 5 --retry-delay 2 --retry-all-errors"

# =============================================================================
# Base image + system packages — single RUN to minimise layers
# =============================================================================
FROM mcr.microsoft.com/devcontainers/base:ubuntu-24.04

ARG GCM_VERSION
ARG GCP_VERSION
ARG BAO_VERSION
ARG NODE_VERSIONS
ARG NODE_DEFAULT
ARG NVM_VERSION
ARG GO_VERSIONS
ARG GO_DEFAULT
ARG GOENV_VERSION
ARG RUSTUP_VERSION
ARG WASM_PACK_VERSION
ARG GCM_CACHE_TIMEOUT
ARG CURL_OPTS

# GID of the host's Docker socket (DooD). On Docker Desktop for Mac this is
# typically root-owned inside the VM regardless of host-side ownership —
# verify with `ls -la ~/.docker/run/docker.sock` on the host. Default 0 (root)
# matches the common Docker Desktop for Mac case.
ARG DOCKER_GID=0

ARG USERNAME=vscode
ARG USER_HOME=/home/${USERNAME}

ENV DEBIAN_FRONTEND=noninteractive

# Puppeteer/Playwright: use the system/Playwright-managed browser rather than
# triggering Puppeteer's own Chromium download.
ENV PUPPETEER_SKIP_CHROMIUM_DOWNLOAD=true
ENV PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium

# =============================================================================
# System packages: build prereqs, chromium, Docker CLI (DooD), GCM,
# Xvfb/x11vnc for headful debugging.
# =============================================================================
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       pass gpg git ca-certificates curl \
       software-properties-common \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* \
    \
    # --- Chromium, chrome-driver (system browser, driver used by Puppeteer via PUPPETEER_EXECUTABLE_PATH) ---
    && add-apt-repository ppa:xtradeb/apps -y \
    && apt-get update \
    && apt-get install -y --no-install-recommends chromium chromium-driver \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* \
    \
    # --- Xvfb + x11vnc for headful browser debugging ---
    && apt-get update \
    && apt-get install -y --no-install-recommends \
       xvfb \
       x11-utils \
       x11vnc \
    && mkdir -p /tmp/.X11-unix \
    && chmod 1777 /tmp/.X11-unix \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* \
    \
    # --- Docker CLI only (no daemon) — DooD talks to the host/Docker Desktop
    #     VM daemon via the bind-mounted socket; Testcontainers inside this
    #     devcontainer launches sibling service containers on that daemon,
    #     exactly as it would on a bare GHA runner. ---
    && install -m 0755 -d /etc/apt/keyrings \
    && curl ${CURL_OPTS} https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
    && chmod a+r /etc/apt/keyrings/docker.asc \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu noble stable" \
       > /etc/apt/sources.list.d/docker.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
       docker-ce-cli \
       docker-buildx-plugin \
       docker-compose-plugin \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* \
    \
    # --- Git Credential Manager ---
    # GCM release assets use x64/arm64 naming; dpkg uses amd64 on x86_64.
    && ARCH=$(dpkg --print-architecture) \
    && if [ "$ARCH" = "amd64" ]; then ARCH=x64; fi \
    && curl ${CURL_OPTS} \
       "https://github.com/git-ecosystem/git-credential-manager/releases/download/v${GCM_VERSION}/gcm-linux-${ARCH}-${GCM_VERSION}.deb" \
       -o /tmp/gcm.deb \
    && apt-get install -y /tmp/gcm.deb \
    && rm /tmp/gcm.deb \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* \
    # Strip accumulated doc/man/info pages from all packages installed so far
    && rm -rf /usr/share/doc/* /usr/share/man/* /usr/share/info/*

# =============================================================================
# Verify PUPPETEER_EXECUTABLE_PATH exists
# =============================================================================
RUN if [ ! -x "$PUPPETEER_EXECUTABLE_PATH" ]; then \
        echo "Error: Chromium not found at $PUPPETEER_EXECUTABLE_PATH"; \
        exit 1; \
    fi

# =============================================================================
# OpenBao CLI — secrets management
# =============================================================================
# OpenBao assets use lowercase "linux" + dpkg-style arch names (amd64/arm64),
# so dpkg --print-architecture maps directly — no translation needed.
RUN BAO_ARCH=$(dpkg --print-architecture) \
    && case "${BAO_ARCH}" in \
         amd64|arm64) ;; \
         *) echo "Unsupported arch: ${BAO_ARCH}"; exit 1 ;; \
       esac \
    && curl ${CURL_OPTS} \
       "https://github.com/openbao/openbao/releases/download/v${BAO_VERSION}/openbao_${BAO_VERSION}_linux_${BAO_ARCH}.tar.gz" \
       -o /tmp/bao.tar.gz \
    && tar -xzf /tmp/bao.tar.gz -C /usr/local/bin bao \
    && rm /tmp/bao.tar.gz \
    && bao --version

# =============================================================================
# Playwright / Puppeteer system dependencies
#
# This installs the ~220 apt packages browsers need to render (codecs, font
# rendering, GTK, gstreamer, etc.) using Playwright's own OS-aware dependency
# resolver — far more reliable than hand-curating package names/versions,
# which drift between Ubuntu releases.
#
# IMPORTANT: this only installs *system libraries*. It does NOT install the
# playwright/puppeteer npm packages or browser binaries — those belong to
# each project's own node_modules and are installed by each project's own
# `npm install` + `npx playwright install`. This keeps the devcontainer a
# general-purpose web-dev base rather than coupled to one project's
# dependency versions.
#
# A throwaway system Node + global playwright package is used purely to
# invoke `install-deps`, then removed.
# =============================================================================
RUN curl ${CURL_OPTS} https://deb.nodesource.com/setup_24.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && npm install -g playwright \
    && npx playwright install-deps chromium \
    && npx playwright install-deps firefox \
    && npx playwright install-deps webkit \
    && npm uninstall -g playwright \
    && apt-get remove -y --purge nodejs \
    && apt-get autoremove -y --purge \
    && apt-get clean \
    && rm -f /etc/apt/sources.list.d/nodesource.list \
    && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* /root/.npm /usr/lib/node_modules \
    # Strip doc/man/info pages added by playwright install-deps
    && rm -rf /usr/share/doc/* /usr/share/man/* /usr/share/info/*

# =============================================================================
# nvm + Node — installed as the non-root user
# =============================================================================
ENV NVM_DIR=${USER_HOME}/.nvm

USER ${USERNAME}
WORKDIR ${USER_HOME}

# Install nvm and all Node versions in one layer, then strip:
#   - npm caches
#   - unused man pages and docs bundled with each node install
RUN curl ${CURL_OPTS} https://raw.githubusercontent.com/nvm-sh/nvm/v${NVM_VERSION}/install.sh | bash \
    && bash -c " \
        source \${NVM_DIR}/nvm.sh \
        && for v in ${NODE_VERSIONS}; do \
               nvm install \$v \
               && nvm exec \$v npm cache clean --force; \
           done \
        && nvm alias default ${NODE_DEFAULT} \
        && nvm cache clear \
    " \
    && find ${USER_HOME}/.nvm/versions -type d -name 'man' -exec rm -rf {} + 2>/dev/null || true \
    && find ${USER_HOME}/.nvm/versions -type d -name 'doc' -exec rm -rf {} + 2>/dev/null || true \
    && find ${USER_HOME}/.nvm/versions -type d -name 'include' -exec rm -rf {} + 2>/dev/null || true \
    && find ${USER_HOME}/.nvm/versions -type d -name 'share' -exec rm -rf {} + 2>/dev/null || true

# =============================================================================
# GCP — GitHub Copilot CLI (standalone binary, no Node dependency)
#
# Mirrors the official gh.io/copilot-install script: download the pinned,
# arch-matched release tarball, verify its checksum, extract the bare `copilot`
# binary to /usr/local/bin. Deliberately NOT installed via npm — the base image
# has no npm at this point (NodeSource node is purged after Playwright deps),
# and nvm-managed Node versions are pruned/ad-hoc by design, so tying copilot
# to any of them would be fragile.
#
# In-container BYOK models come from the repo's providers.json, bind-mounted
# read-only at ~/.copilot/providers.json (host LM Studio via
# host.docker.internal). COPILOT_MODEL (docker-compose.yml) picks the default
# as PROVIDER-NAME/MODEL-ID.
# GitHub-hosted features (GitHub MCP server, code search) need a separate
# one-time `copilot` /login device-code flow; the token persists in ~/.copilot.
#
# Pre-create ~/.copilot owned by the container user: without this, the named
# volume mounted there starts out owned by root and the CLI can't write to it.
# =============================================================================
USER root
RUN GCP_ARCH=$(dpkg --print-architecture) \
    && case "${GCP_ARCH}" in \
         amd64) GCP_ARCH="x64" ;; \
         arm64) GCP_ARCH="arm64" ;; \
         *) echo "Unsupported arch: ${GCP_ARCH}" >&2; exit 1 ;; \
       esac \
    # Download under the release filename — sha256sum -c verifies by name, so a
    # renamed tarball would silently fail the check.
    && curl ${CURL_OPTS} \
       "https://github.com/github/copilot-cli/releases/download/v${GCP_VERSION}/copilot-linux-${GCP_ARCH}.tar.gz" \
       -o "/tmp/copilot-linux-${GCP_ARCH}.tar.gz" \
    && curl ${CURL_OPTS} \
       "https://github.com/github/copilot-cli/releases/download/v${GCP_VERSION}/SHA256SUMS.txt" \
       -o /tmp/SHA256SUMS.txt \
    && (cd /tmp && grep " copilot-linux-${GCP_ARCH}\.tar\.gz\$" SHA256SUMS.txt | sha256sum -c -) \
    && tar -xzf "/tmp/copilot-linux-${GCP_ARCH}.tar.gz" -C /usr/local/bin copilot \
    && chmod 0755 /usr/local/bin/copilot \
    && rm "/tmp/copilot-linux-${GCP_ARCH}.tar.gz" /tmp/SHA256SUMS.txt \
    # Stable node/npm/npx shims on PATH for non-interactive consumers (e.g.
    # copilot's stdio MCP servers spawn `npx` directly, without sourcing the
    # shell profile). Points at the nvm default version; interactive shells
    # still get per-project switching via _load_versions in
    # ~/.devcontainer/shell/common.sh. nvm's node/npm/npx are symlinks into
    # ~/.nvm, so resolve them before linking.
    && NODE_REAL="$(bash -c "source \${NVM_DIR}/nvm.sh && readlink -f \"\$(nvm which ${NODE_DEFAULT})\"")" \
    && ln -sf "${NODE_REAL}" /usr/local/bin/node \
    && NPM_BIN="$(dirname "${NODE_REAL}")/../lib/node_modules/npm/bin" \
    && ln -sf "${NPM_BIN}/npm-cli.js" /usr/local/bin/npm \
    && ln -sf "${NPM_BIN}/npx-cli.js" /usr/local/bin/npx \
    && copilot --version

# =============================================================================
# goenv + Go — installed as the non-root user
# =============================================================================
ENV GOENV_ROOT=${USER_HOME}/.goenv
ENV GOPATH=${USER_HOME}/go
ENV PATH="${GOENV_ROOT}/bin:${PATH}"

# Install goenv and all Go versions in one layer. goenv 3 is a single binary from
# its releases; the repo's master branch is the old bash version, don't clone it.
#
# IMPORTANT: `default-tools disable` must come before `goenv install`. By default,
# every install also compiles gopls, golangci-lint, staticcheck and delve, and
# keeps their sources and build caches, which adds about a gigabyte. The setting is
# stored in ${GOENV_ROOT}, so it also applies to installs in the running container.
#
# Tests and docs are stripped. `src` and `pkg` have to stay: `go build` needs them,
# as the smoke test checks. The size guard fails the build if anything unexpected
# gets installed.
RUN GOENV_ARCH=$(dpkg --print-architecture) \
    && case "${GOENV_ARCH}" in \
         amd64|arm64) ;; \
         *) echo "Unsupported arch: ${GOENV_ARCH}" >&2; exit 1 ;; \
       esac \
    && GOENV_TAR="goenv_${GOENV_VERSION}_linux_${GOENV_ARCH}.tar.gz" \
    && GOENV_URL="https://github.com/go-nv/goenv/releases/download/${GOENV_VERSION}" \
    && curl ${CURL_OPTS} "${GOENV_URL}/${GOENV_TAR}" -o "/tmp/${GOENV_TAR}" \
    && curl ${CURL_OPTS} "${GOENV_URL}/goenv_${GOENV_VERSION}_checksums.txt" -o /tmp/goenv_checksums.txt \
    && (cd /tmp && grep " ${GOENV_TAR}\$" goenv_checksums.txt | sha256sum -c -) \
    && mkdir -p ${GOENV_ROOT}/bin \
    && tar -xzf "/tmp/${GOENV_TAR}" -C ${GOENV_ROOT}/bin goenv \
    && rm "/tmp/${GOENV_TAR}" /tmp/goenv_checksums.txt \
    && goenv tools default-tools disable \
    && for v in ${GO_VERSIONS}; do goenv install --quiet "$v" || exit 1; done \
    && goenv use ${GO_DEFAULT} --global \
    && find ${GOENV_ROOT}/versions -type d -name 'testdata' -prune -exec rm -rf {} + \
    && find ${GOENV_ROOT}/versions -mindepth 2 -maxdepth 2 -type d \
         \( -name 'test' -o -name 'doc' -o -name 'api' \) -exec rm -rf {} + \
    && echo 'package main; import "fmt"; func main() { fmt.Println("go build OK") }' > /tmp/smoke.go \
    && GOCACHE=/tmp/gocache GOTOOLCHAIN=local \
       ${GOENV_ROOT}/versions/${GO_DEFAULT}/bin/go build -o /tmp/smoke /tmp/smoke.go \
    && /tmp/smoke \
    && rm -rf /tmp/smoke /tmp/smoke.go /tmp/gocache \
    && goenv --version \
    && GOENV_MB=$(du -sm ${GOENV_ROOT} | cut -f1) \
    && GOENV_MAX_MB=$((50 + 300 * $(echo ${GO_VERSIONS} | wc -w))) \
    && echo "goenv + Go: ${GOENV_MB} MB (limit ${GOENV_MAX_MB} MB)" \
    && [ "${GOENV_MB}" -le "${GOENV_MAX_MB}" ] \
    # The layer above runs as root (USER context inherited from the GCP section),
    # so everything under ~/.goenv — including shims/ — ends up root-owned and
    # `goenv rehash` fails for the container user. Hand it back in the same layer
    # to avoid a separate chown-only layer that duplicates the entire Go tree.
    && chown -R ${USERNAME}:${USERNAME} ${GOENV_ROOT}

# =============================================================================
# Rust — rustup + wasm-pack only; the toolchain is NOT in the image
#
# A toolchain with the wasm32 target is ~850 MB, so it lives in the rust-cache
# named volume (see compose), next to downloaded crates and build output. Run
# `rust-setup` once in the container to install it, and again to update it
# (scripts/shell/common.sh).
#
# rustup is one binary that acts as cargo, rustc, etc. depending on the name it
# is called by. Linked into /usr/local/bin so that the tools are on PATH in any
# kind of shell. rustup-init is that same binary.
#
# CARGO_TARGET_DIR keeps build output out of /workspace, which is shared with
# the macOS host: cargo doesn't notice when the other OS has replaced a binary
# in ./target, and tries to run it. All projects share the one directory.
#
# Linking needs a C compiler, which earlier layers bring in — checked here so
# that the build fails if that ever changes.
# =============================================================================
ENV RUSTUP_HOME=${USER_HOME}/.cache/rust/rustup
ENV CARGO_HOME=${USER_HOME}/.cache/rust/cargo
ENV CARGO_TARGET_DIR=${USER_HOME}/.cache/rust/target
ENV WASM_PACK_CACHE=${USER_HOME}/.cache/rust/wasm-pack

USER root
RUN RUST_ARCH=$(dpkg --print-architecture) \
    && case "${RUST_ARCH}" in \
         amd64) RUST_ARCH="x86_64" ;; \
         arm64) RUST_ARCH="aarch64" ;; \
         *) echo "Unsupported arch: ${RUST_ARCH}" >&2; exit 1 ;; \
       esac \
    && RUSTUP_URL="https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/${RUST_ARCH}-unknown-linux-gnu/rustup-init" \
    && curl ${CURL_OPTS} "${RUSTUP_URL}" -o /tmp/rustup-init \
    && curl ${CURL_OPTS} "${RUSTUP_URL}.sha256" -o /tmp/rustup-init.sha256 \
    && echo "$(cut -d' ' -f1 /tmp/rustup-init.sha256)  /tmp/rustup-init" | sha256sum -c - \
    && install -m 0755 /tmp/rustup-init /usr/local/bin/rustup \
    && for tool in cargo cargo-clippy cargo-fmt clippy-driver rust-analyzer rust-gdb rust-lldb rustc rustdoc rustfmt; do \
           ln -s rustup "/usr/local/bin/${tool}"; \
       done \
    && WASM_PACK="wasm-pack-v${WASM_PACK_VERSION}-${RUST_ARCH}-unknown-linux-musl" \
    && curl ${CURL_OPTS} \
       "https://github.com/rustwasm/wasm-pack/releases/download/v${WASM_PACK_VERSION}/${WASM_PACK}.tar.gz" \
       -o /tmp/wasm-pack.tar.gz \
    && tar -xzf /tmp/wasm-pack.tar.gz -C /tmp "${WASM_PACK}/wasm-pack" \
    && install -m 0755 "/tmp/${WASM_PACK}/wasm-pack" /usr/local/bin/wasm-pack \
    && RUSTUP_HOME=/tmp/rustup-home rustup --version \
    && wasm-pack --version \
    && command -v cc \
    && rm -rf /tmp/rustup-init* /tmp/rustup-home "/tmp/${WASM_PACK}" /tmp/wasm-pack.tar.gz

# =============================================================================
# GCM — system config as root
# =============================================================================
USER root
# `git-credential-manager configure` writes the helper into the GLOBAL config,
# which compose bind-mounts over with the host's ~/.gitconfig (or a CI stub).
# Also set it at system scope so the helper survives any global-config overwrite.
RUN git-credential-manager configure \
    && git config --system credential.helper /usr/local/bin/git-credential-manager \
    && git config --system credential.gitHubAuthModes devicecode \
    && git config --system credential.credentialStore cache \
    && git config --system credential.cacheOptions "--timeout ${GCM_CACHE_TIMEOUT}" \
    && git config --system fetch.prune true \
    && git config --system fetch.pruneTags false \
    && git config --system remote.origin.prune true \
    && git config --system advice.statusHints true \
    && chmod 644 /etc/gitconfig

# =============================================================================
# DooD — give vscode access to the bind-mounted host Docker socket.
#
# On Docker Desktop for Mac, the socket as seen *inside* this container is
# owned by root:root regardless of its apparent ownership on the macOS side
# (Docker Desktop's VM presents its own internal ownership, not a host
# UID/GID translation). DOCKER_GID therefore defaults to 0 (root) — joining
# vscode to GID 0 is the standard, narrow fix for this specific scenario.
# Verified safe: no unexpected group-writable files exist outside the
# intentionally-mounted sockets (checked via
# `find / -xdev -group root -perm -020 -type f`).
# =============================================================================
RUN if getent group ${DOCKER_GID} > /dev/null; then \
        EXISTING_GROUP=$(getent group ${DOCKER_GID} | cut -d: -f1); \
        usermod -aG ${EXISTING_GROUP} ${USERNAME}; \
    else \
        groupadd -g ${DOCKER_GID} docker-host \
        && usermod -aG docker-host ${USERNAME}; \
    fi

# Pre-create the Playwright cache dir with correct ownership so the named
# volume mounted here (see compose) comes up owned by vscode, not root.
RUN mkdir -p ${USER_HOME}/.cache \
    && chown ${USERNAME}:${USERNAME} ${USER_HOME}/.cache \
    && mkdir -p ${USER_HOME}/.cache/ms-playwright \
    && chown -R ${USERNAME}:${USERNAME} ${USER_HOME}/.cache/ms-playwright

# Same for the rust-cache named volume.
RUN mkdir -p ${USER_HOME}/.cache/rust \
    && chown -R ${USERNAME}:${USERNAME} ${USER_HOME}/.cache/rust

# Pre-create ~/.copilot with correct ownership for the same reason (the
# copilot-state named volume mounts here — see compose). The CLI itself is
# installed as root in the GCP layer above; this only prepares the state dir.
RUN mkdir -p ${USER_HOME}/.copilot \
    && chown -R ${USERNAME}:${USERNAME} ${USER_HOME}/.copilot

# =============================================================================
# Shell profiles
#
# Shared environment + helpers live in scripts/shell/ (single source of truth,
# edited in the repo instead of inline heredocs). Per-shell stubs wire the
# version-switch trigger and are appended to the user's rc files.
# =============================================================================
USER ${USERNAME}

COPY --chown=${USERNAME}:${USERNAME} scripts/shell/ ${USER_HOME}/.devcontainer/shell/

RUN <<'EOF' tee -a ${USER_HOME}/.bashrc
# devcontainer shell environment (shared with zsh via ~/.devcontainer/shell/)
[ -r "${HOME}/.devcontainer/shell/bash.rc" ] && . "${HOME}/.devcontainer/shell/bash.rc"
EOF

RUN <<'EOF' tee -a ${USER_HOME}/.zshrc
# devcontainer shell environment (shared with bash via ~/.devcontainer/shell/)
[ -r "${HOME}/.devcontainer/shell/zsh.rc" ] && . "${HOME}/.devcontainer/shell/zsh.rc"
EOF

# =============================================================================
# Final working directory
# =============================================================================
WORKDIR /workspace
CMD ["sleep", "infinity"]
