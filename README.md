# dev-container

> A webdev workstation for multiple projects

![Development Container Workstation](docs/images/dev-container.jpg)

This project delivers a Linux/ARM64 web development workstation (builds on Linux/AMD64, too) optimized for Docker Desktop on macOS, designed to streamline modern full-stack workflows with automatic Node.js and Go version switching. It provides comprehensive browser testing capabilities via Playwright and Puppeteer across all three engines—including headful debugging via VNC—while integrating essential sidecar services like Caddy for SSL authentication testing and OpenBao for secrets management. The environment also features Docker-outside-of-Docker (DooD) support for running Testcontainers against the host daemon, backed by a secure, auto-maintained seccomp profile.

![Compose Visualization](docs/architecture.svg)

## v1.14.3

### Release Notes

#### New Security Document
* [Local AI Security](docs/security/local-ai-security.md)

#### Breaking Copilot-cli Support Change
* Now uses `providers.json` to define the local AI model, port, and capabilities.
* Removed the previous .env variables, except CONTEXT7_API_KEY for the MCP server.
* New COPILOT_MODEL environment variable selects the definition at startup from the providers.json by `provider/id` value.

#### Package Updates
| Package | Previous Version | Current Version |
| --- | --- | --- |
| Copilot-cli | 1.0.123 | 1.0.125 |

> Small service bump

> v1.14.0 Added Github Copilot-CLI to allow the use of local AI provided by the host

### Versions

| Package | Version(s) |
| --- | --- |
| Node | 22, 24 |
| Nvm | 0.41.0 |
| Golang | 1.27.4 |
| Goenv | 3.2.3 |
| GCM | 3.1.0 |
| Bao | 2.7.3 |
| Copilot | 1.0.125 |
| Caddy | serfriz/caddy-duckdns:2.11.9 |

> Update all package version pins in .env file: Nvm, Goenv, GCM, GCP, BAO, Caddy
> Update language version support and default version at top of `docker-compose.yml`

### Features

* Multiple Node.js versions (nvm) + multiple Go versions \(goenv\)
* Base Chromium
* GCM \(git-credential-manager\) with an in-memory cache store \(that expires and requires re-login\)
  - May need to run `printf "protocol=https\nhost=github.com\n" | git credential-manager erase` in the container to force clear the cache and reauthenticate. Shell functions:
    - `git-check` - check GCM cache state for credential reauth
    - `git-check-remote` - check local/remote tracking state for repo
  - Run `git credential-manager diagnose` to check cache state
  - Run `printf "protocol=https\nhost=github.com\n" | git credential-manager get` to manually check cache credential state
  - Host projects directory is direct bind mounted to `/workspace`
* DooD \(Docker-outside-of-Docker\) via host socket, GID group membership
* Docker Testcontainers support via DooD
* Playwright/Puppeteer system dependencies \(via playwright install-deps, **all three engines**\)
* Xvfb + x11vnc for headful browser debugging, with on-demand start/stop helpers. Shell Functions:
    - `xvfb-start` - start xvfb and xvfb x11vnc for visual browser debugging \(attach with tigerVnc or client that allows nopw\)
    - `xvfb-stop` - stop xvfb and xvfb x1llvnc
* Named volume for shared Playwright browser-binary cache across rebuilds
* Caddy duckdns challenge build sidecar with reverse proxy for auth/app host cookie auth pattern with true SSL testing
  - DEVCONTAINER_NETWORK name supplied to env for projects
  - Projects add to the base Caddyfile, write additions to `/etc/caddy/conf.d/*.Caddyfile` in container
  - See [docs](docs/per-project-caddy.md)
* Shell bash and zsh profile auto-switching for Node/Go versions based on .nvmrc/.go-version
* seccomp profile generated from docker default source, merge Chromium zygote sandbox required syscalls
  - run `scripts/update-chrome-seccomp.sh` to update `chrome.json` seccomp profile [see below](#github-actions-and-seccomp-maintenance)
  - seccomp profile is automatically maintained from docker source through Github Actions Weekly job
* Openbao secrets vault sidecar with workstation bao client
  - `bao kv {get,put,list}` command ready
  - Preconfigured `secret` and `apps` paths
* GitHub Copilot CLI \(standalone binary, no Node dependency\) wired to a host local-AI server via BYOK
  - See [Copilot CLI in the container](#copilot-cli-in-the-container)

## Copilot CLI in the container

The `dev-workstation` image ships the GitHub Copilot CLI \(pinned by `GCP_VERSION`\). Open a terminal in the container and run `copilot`.

**Local AI via BYOK.** Model requests go to an OpenAI-compatible server on the host \(e.g. LM Studio\). The provider and models are defined in a container-specific [providers.json](providers.json), bind-mounted read-only at `~/.copilot/providers.json`. It is maintained separately from any `providers.json` on the host, which is never mounted.

| Setting | Where |
| --- | --- |
| Server URL | `providers[].baseUrl` — `http://host.docker.internal:1234/v1` \(the file can't read env vars, so the port is set here\) |
| Model name sent to LM Studio | `models[].wireModel` — must exactly match the id served by LM Studio \(check its `/v1/models` endpoint\) |
| Reasoning levels | `models[].capabilities.supports.reasoning_effort` |
| Default model | `COPILOT_MODEL` in `docker-compose.yml` \(`x-copilot-env`\), as `PROVIDER-NAME/MODEL-ID` from `providers.json` — defaults to `lmstudio/qwen4-35b-a3b`; override with `COPILOT_MODEL` in `.env` |

The model must support tool calling and streaming, or the CLI will error. Choose the reasoning level with `copilot --reasoning-effort xhigh`, or in `/model` with the left/right arrow keys. After editing `providers.json` on the host, restart the CLI; if the change doesn't show up, restart the container \(single-file bind mounts can go stale when an editor replaces the file\).

**GitHub features \(optional, one-time login\).** BYOK covers model calls only. GitHub-hosted features — the built-in GitHub MCP server, code search, `/delegate` — need a separate GitHub sign-in. Run `copilot` in the container and `/login`; headless/devcontainer environments default to the device-code flow \(enter the shown code at github.com/login/device\). The token persists in the `copilot-state` named volume across rebuilds. Note: GCM credentials are git-only and are *not* visible to the Copilot CLI.

**MCP servers.** Like `providers.json`, a container-specific [mcp-config.json](mcp-config.json) is bind-mounted read-only at `~/.copilot/mcp-config.json`; your host agents dir \(`~/.copilot/agents`\), if present, is mounted read-only too. The Context7 server key comes from `CONTEXT7_API_KEY` in `.env` \(expanded at runtime, never stored in the repo\).

## Usage

Build, run container
```bash
docker compose up -d
```

> On the host, attach to running container `dev-env` from your development environment.

## Github Actions and Seccomp Maintenance

The custom seccomp profile for this dev-container, `chrome.json`, adds a few syscall allowances to the standard default docker seccomp profile to allow chromium to manage the sandbox and namespaces.

To get the latest verion of the standard default docker seccomp profile from source run:

```bash
curl -fsSL https://raw.githubusercontent.com/moby/profiles/refs/heads/main/seccomp/default.json -o ./seccomp/docker-default.json
```

To update the custom seccomp profile for this dev-container, `chrome.json`:

```bash
./scripts/update-chrome-seccomp.sh --input seccomp/docker-default.json --out chrome.json
```

The `update-seccomp-profile.yml` GitHub Action runs weekly to:
  * Detect upstream changes in Docker's default seccomp profile by comparing against our local baseline \(`./seccomp/docker-default.json`\).
  * Refresh the local copy if updates are found.
  * Regenerate the custom dev-container profile \(`chrome.json`\) with necessary Chromium exceptions.


## Security

> Document Links

* Full analysis on this dev-container's [security](docs/security/security.md) profile, and architecture decisions. Covers why DinD is not required on MacOS for a typical developer threat model.

* A discussion of the trade-offs between [DinD and DooD](docs/security/dind-dood-security.md).

* Risks specific to [local AI](docs/security/local-ai-security.md): Copilot CLI in the container reaching LM Studio on the host.

![ARM64 Development Workstation](docs/images/dev-container-2.png)