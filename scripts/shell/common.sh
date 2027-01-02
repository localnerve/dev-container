# =============================================================================
# Shared devcontainer shell environment — sourced by both bash and zsh.
# Shell-specific wiring lives in the per-shell stubs that source this file:
#   - scripts/shell/bash.rc  (alias-based cd/pushd/popd triggers)
#   - scripts/shell/zsh.rc   (chpwd hook trigger)
# =============================================================================

# chrome
export CHROME_BIN=/usr/bin/chromium
export CHROMEDRIVER_BIN=/usr/bin/chromedriver

# nvm
export NVM_DIR="${HOME}/.nvm"
[ -s "${NVM_DIR}/nvm.sh" ] && \. "${NVM_DIR}/nvm.sh"

# An interrupted `nvm install` (ctrl+c, closed terminal) leaves its per-version
# mkdir lock behind in ${NVM_DIR}/.cache/locks/, and nvm then blocks every later
# install waiting for it — by default forever (NVM_INSTALL_LOCK_STALE=0). Steal
# locks abandoned more than 15 minutes ago so a hung shell can't outlive the
# install that created it.
export NVM_INSTALL_LOCK_STALE="${NVM_INSTALL_LOCK_STALE:-15}"

# goenv
export GOENV_ROOT="${HOME}/.goenv"
export GOPATH="${HOME}/go"
export GOENV_DISABLE_GOPATH=1
export PATH="${GOENV_ROOT}/bin:${PATH}"
eval "$(goenv init -)"
export PATH="${PATH}:${GOPATH}/bin"

# rust — RUSTUP_HOME, CARGO_HOME, CARGO_TARGET_DIR and WASM_PACK_CACHE are set in
# the image. This adds the programs from `cargo install`.
export PATH="${PATH}:${CARGO_HOME}/bin"

# Install or update the Rust toolchain in the rust-cache volume. A project's
# rust-toolchain.toml takes precedence over the default that this sets.
# Usage: rust-setup [toolchain]   e.g. rust-setup 1.101.0 (default: stable)
rust-setup() {
    local toolchain="${1:-stable}"

    rustup toolchain install "${toolchain}" \
        --profile minimal \
        --component rustfmt,clippy \
        --target wasm32-unknown-unknown \
        --no-self-update \
        && rustup default "${toolchain}" \
        && rustup set profile minimal \
        && rustup set auto-self-update disable \
        && rustc --version \
        && wasm-pack --version
}

# Install the version pinned in .nvmrc in the background so shell startup and
# cd never block on a download. A pidfile guard keeps multiple shells from
# spawning duplicate installs; nvm's own per-version lock serializes anything
# that slips through. Progress lands in ~/.cache/nvm-autoinstall/<version>.log.
_nvm_install_pinned_background() {
    local version="$1"
    local state_dir="${XDG_CACHE_HOME:-${HOME}/.cache}/nvm-autoinstall"
    local safe_version pidfile logfile installer_pid

    safe_version="$(printf '%s' "${version}" | tr -c 'a-zA-Z0-9._+' '_')"
    pidfile="${state_dir}/${safe_version}.pid"
    logfile="${state_dir}/${safe_version}.log"

    if ! command mkdir -p "${state_dir}" 2>/dev/null; then
        echo "node ${version}: cannot write to ${state_dir} — run 'nvm install' manually." >&2
        return 1
    fi

    # Another shell is already installing this version.
    if [[ -s "${pidfile}" ]] && kill -0 "$(cat "${pidfile}")" 2>/dev/null; then
        echo "node ${version}: background install already running (log: ${logfile})"
        return 0
    fi

    command rm -f "${pidfile}"
    nohup bash -c '
        . "${NVM_DIR}/nvm.sh"
        nvm install "$1"
        rc=$?
        command rm -f "$2"
        exit $rc
    ' _ "${version}" "${pidfile}" >"${logfile}" 2>&1 &
    installer_pid=$!
    printf '%s\n' "${installer_pid}" > "${pidfile}"

    echo "node ${version} (pinned in .nvmrc) is not installed — installing in the background."
    echo "  progress: ${logfile}"
    echo "  it will be picked up on the next cd or new shell; this shell keeps node $(nvm version)."
}

# auto-switch Node/Go versions based on .nvmrc/.go-version in the current dir.
# Triggered by the sourcing shell's stub (bash: cd/pushd/popd aliases; zsh: chpwd).
_load_versions() {
    local node_version
    node_version="$(nvm version)"
    local nvmrc_path
    nvmrc_path="$(nvm_find_nvmrc)"

    if [[ -n "$nvmrc_path" ]]; then
        local nvmrc_version
        nvmrc_version="$(cat "${nvmrc_path}")"
        local nvmrc_node_version
        nvmrc_node_version="$(nvm version "${nvmrc_version}")"
        if [[ "$nvmrc_node_version" == "N/A" ]]; then
            _nvm_install_pinned_background "${nvmrc_version}"
        elif [[ "$nvmrc_node_version" != "$node_version" ]]; then
            nvm use
        fi
    elif [[ "$node_version" != "$(nvm version default)" ]]; then
        echo "Reverting to nvm default version"
        nvm use default
    fi

    # goenv's shims pick the version from .go-version by themselves. Only say so
    # when that version is missing.
    if [[ -r .go-version ]] && ! goenv version-name > /dev/null 2>&1; then
        echo "go $(cat .go-version) (pinned in .go-version) is not installed — run 'goenv install'."
    fi

    # Background fetch if in a git repo
    if git rev-parse --git-dir > /dev/null 2>&1; then
        git fetch --all --quiet 2>/dev/null &
    fi
}

# Run once on shell startup to handle the initial working directory
_load_versions

# --- Xvfb + x11vnc on-demand helpers for headful browser debugging ---
# DISPLAY=:99 is set globally via ENV in the image. Headless test runs are
# unaffected; only headful runs (headless:false / page.pause()) need
# xvfb-start first. Connect a VNC client to localhost:5900 to watch live.
xvfb-start() {
    export DISPLAY=:99
    if ! pgrep -f "Xvfb :99" > /dev/null; then
        Xvfb :99 -screen 0 1920x1080x24 &
        sleep 1
        echo "Xvfb started on :99"
    else
        echo "Xvfb already running on :99"
    fi

    if ! pgrep -f "x11vnc.*:99" > /dev/null; then
        x11vnc -display :99 -forever -shared -nopw -quiet &
        echo "x11vnc started, connect on port 5900"
    else
        echo "x11vnc already running"
    fi
}

xvfb-stop() {
    unset DISPLAY
    pkill -f "x11vnc.*:99"
    pkill -f "Xvfb :99"
    echo "Xvfb and x11vnc stopped"
}

git-check() {
  # Attempt to peek at the remote using the current credentials
  if git ls-remote --exit-code origin HEAD > /dev/null 2>&1; then
    echo "✅ GCM Cache is active. Ready to pull."
  else
    echo "❌ GCM Cache has expired or is out of sync!"
    echo "Run: printf 'protocol=https\nhost=github.com\n' | git credential-manager erase"
  fi
}

git-check-remote() {
  local branch
  branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
  if [ -z "$branch" ]; then
    echo "Not in a git repository"
    return 1
  fi

  echo "Fetching remote state..."
  git fetch --quiet

  local local_sha remote_sha base_sha
  local_sha=$(git rev-parse HEAD)
  remote_sha=$(git rev-parse "@{u}" 2>/dev/null)

  if [ -z "$remote_sha" ]; then
    echo "No upstream tracking branch set for '${branch}'"
    return 1
  fi

  base_sha=$(git merge-base HEAD "@{u}")

  if [ "$local_sha" = "$remote_sha" ]; then
    echo "Up to date with remote."
  elif [ "$local_sha" = "$base_sha" ]; then
    echo "Behind remote — $(git rev-list HEAD..@{u} --count) commit(s) to pull."
  elif [ "$remote_sha" = "$base_sha" ]; then
    echo "Ahead of remote — $(git rev-list @{u}..HEAD --count) commit(s) to push."
  else
    echo "Diverged from remote — $(git rev-list HEAD..@{u} --count) to pull, $(git rev-list @{u}..HEAD --count) to push."
  fi
}
