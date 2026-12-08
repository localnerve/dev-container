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

# goenv
export GOENV_ROOT="${HOME}/.goenv"
export GOPATH="${HOME}/go"
export GOENV_DISABLE_GOPATH=1
export PATH="${GOENV_ROOT}/bin:${PATH}"
eval "$(goenv init -)"
export PATH="${PATH}:${GOPATH}/bin"

# auto-switch Node/Go versions based on .nvmrc/.go-version in the current dir.
# Triggered by the sourcing shell's stub (bash: cd/pushd/popd aliases; zsh: chpwd).
_load_versions() {
    local node_version
    node_version="$(nvm version)"
    local nvmrc_path
    nvmrc_path="$(nvm_find_nvmrc)"

    if [[ -n "$nvmrc_path" ]]; then
        local nvmrc_node_version
        nvmrc_node_version="$(nvm version "$(cat "${nvmrc_path}")")"
        if [[ "$nvmrc_node_version" == "N/A" ]]; then
            nvm install
        elif [[ "$nvmrc_node_version" != "$node_version" ]]; then
            nvm use
        fi
    elif [[ "$node_version" != "$(nvm version default)" ]]; then
        echo "Reverting to nvm default version"
        nvm use default
    fi

    if [[ -f .go-version && -r .go-version ]]; then
        goenv local "$(cat .go-version)"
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
