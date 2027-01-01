# AGENTS.md — Agent Guide for dev-container

Instructions for AI agents (and humans) maintaining this repository. Follow these
routines exactly; they exist because each step caught a real problem at least once.

## Repository layout (version-relevant files)

| File | Role |
| --- | --- |
| `.env.example` | Source of truth + discovery links for all pinned dependency versions |
| `.env` | Local, gitignored copy — must be kept in step with `.env.example` pins |
| `docker-compose.yml` | Build-arg defaults (`x-dev-build`) and sidecar image tags (`CDD_VERSION`, `BAO_VERSION`) |
| `Dockerfile` | `ARG` version defaults (must match compose defaults) |
| `.github/workflows/verify.yml` | CI env pins for `CDD_VERSION` / `BAO_VERSION` (compose interpolates these without defaults) |
| `README.md` | Versions table + link to current release notes only |
| `docs/releases/<version>.md` | One file per release; full release notes live here, never in README |

## Release maintenance routine

Run this whenever `.env.example` pins are older than upstream latest.

### 1. Discover latest versions

For each variable at the top of `.env.example`, follow its link and determine the
latest version:

- **GitHub releases** (GCM, GCP/copilot-cli, BAO/openbao, NVM, GOENV, WASM_PACK): use the
  GitHub API (`https://api.github.com/repos/<owner>/<repo>/releases/latest`) or
  the releases page.
- **Git tags** (RUSTUP/rust-lang/rustup): rustup has no GitHub releases, use the
  highest tag.
- **Docker Hub tags** (CDD/serfriz/caddy-duckdns): query
  `https://hub.docker.com/v2/repositories/serfriz/caddy-duckdns/tags`.

Gotchas learned the hard way:

- GitHub's `/releases/latest` returns only *stable* releases. GCM `v3.1.0` is a
  **prerelease**, so the API reports `v3.0.2` as "latest" while this repo pins
  `3.1.0`. Always list all recent releases and compare against the current pin —
  never blindly downgrade to what `/releases/latest` says.
- After a build, check that `goenv --version` in the image matches the pin. An earlier
  Dockerfile cloned goenv's `master` branch and ignored `GOENV_VERSION` for months.
- goenv 3 installs four Go tools with every Go version unless `default-tools disable`
  runs first. Keep that step and the size guard in the Dockerfile.
- Docker Hub tag lists include floating tags (`latest`, `2`, `2.11`) — pick the
  highest concrete semver tag, not a moving alias.

### 2. Classify every bump — STOP on major

Compare current pin → latest for each package:

- **Major** (e.g. 2.x → 3.x): **stop immediately and alert the user.** Do not
  apply, do not build. Wait for explicit approval before touching a major bump.
- **Minor / patch**: proceed.
- Already at latest: record it in the release notes ("no change") and move on.

### 3. Verify release assets exist before editing pins

For each version you plan to pin, confirm the exact download URLs used by the
Dockerfile return HTTP 200 (HEAD or `-o /dev/null -w '%{http_code}'`):

- GCM: `https://github.com/git-ecosystem/git-credential-manager/releases/download/v<VER>/gcm-linux-<arch>-<VER>.deb`
- BAO: `https://github.com/openbao/openbao/releases/download/v<VER>/openbao_<VER>_linux_<arch>.tar.gz`
- GCP: `.../copilot-cli/releases/download/v<VER>/copilot-linux-<arch>.tar.gz` **and** `SHA256SUMS.txt` (the Dockerfile verifies checksums by filename)
- GOENV: `https://github.com/go-nv/goenv/releases/download/<VER>/goenv_<VER>_linux_<arch>.tar.gz` **and** `goenv_<VER>_checksums.txt`
- RUSTUP: `https://static.rust-lang.org/rustup/archive/<VER>/<x86_64|aarch64>-unknown-linux-gnu/rustup-init` **and** `rustup-init.sha256`
- WASM_PACK: `https://github.com/rustwasm/wasm-pack/releases/download/v<VER>/wasm-pack-v<VER>-<x86_64|aarch64>-unknown-linux-musl.tar.gz`
- NVM: `https://raw.githubusercontent.com/nvm-sh/nvm/v<VER>/install.sh`

### 4. Update every pin location

A version lives in up to five places — update all of them in one changeset:

1. `.env.example` (and the local gitignored `.env`, including its date comments)
2. `docker-compose.yml` — `x-dev-build` build-arg defaults; sidecar images pick versions up via `${CDD_VERSION}` / `${BAO_VERSION}` from `.env`
3. `Dockerfile` — `ARG` defaults (must equal compose defaults)
4. `.github/workflows/verify.yml` — `CDD_VERSION` / `BAO_VERSION` env pins
5. `README.md` — Versions table

Language versions (`NODE_VERSIONS`, `GO_VERSIONS`) are separate from dependency
pins; only change them when explicitly asked. The Rust toolchain has no pin: it is
installed into the `rust-cache` volume by `rust-setup`, never into the image.

### 5. Build and verify (see rules below)

### 6. Document the release

- Create `docs/releases/<new-version>.md` with the package update table
  (previous → current, bump type), notable changes, and any "already at latest"
  notes. Bump the patch version unless the changeset warrants more.
- README.md keeps **only** a link to the current release notes plus previous
  releases — never inline release detail in README again.
- Update the README Versions table to match the new pins.

## Docker image build & size verification rules

A release is not done until the image builds cleanly at roughly its current size.

1. **Baseline** (if a local docker daemon is available): record the current image
   size before rebuilding:

   ```bash
   docker image inspect devcontainer-workstation:latest --format '{{.Size}}'
   # Baseline as of v1.15.0: 5063892433 bytes (~5.06 GB)
   ```

2. **Build must succeed with no errors:**

   ```bash
   docker compose build dev-workstation
   ```

   Exit code 0, and the in-image verification steps (`bao --version`,
   `copilot --version`, `rustup --version`, `wasm-pack --version`) must pass — they fail the build if a pinned download is
   broken.

3. **Size check — "roughly the same size":** the new image must be within
   **±5%** of the baseline (≈4.8–5.3 GB against the 5.06 GB baseline). Patch/minor
   dependency bumps should move the size by well under 1%; a larger delta means
   something unexpected got installed — investigate before shipping.

4. **If no local docker daemon is available**, say so explicitly in the report and
   mark the size check as *not run* — do not claim verification you did not do.
   CI (`verify.yml`) covers build success on PRs but has no size gate.

5. Clean up: remove any temporary files created during verification (keep `tmp/`
   for session artifacts only; it is gitignored).

## Session hygiene

- Keep `tmp/session-resume-packet.md` current: seed prompt, module status,
  lessons learned. Update it at the end of each work module.
- One module per session; report what changed and what's next before starting
  another.