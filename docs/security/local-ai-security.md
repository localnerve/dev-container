# Local AI Security: Copilot CLI to LM Studio on the Host

Security considerations specific to running GitHub Copilot CLI inside the dev-container against a local model served by LM Studio on the macOS host. For the container's broader risks (the Docker socket, seccomp), see [security.md](security.md).

## The Path

```
copilot (dev-env)  --HTTP-->  host.docker.internal:1234  -->  LM Studio (macOS host)
```

- `providers.json` (bind-mounted read-only at `~/.copilot/providers.json`) points Copilot CLI at `http://host.docker.internal:1234/v1`.
- `extra_hosts: host.docker.internal:host-gateway` makes the name resolve in the container. Docker Desktop for Mac provides it anyway.
- **Every container can use this path, not just `dev-env`.** Containers started through the bind-mounted Docker socket (Testcontainers, project compose stacks) can reach `host.docker.internal:1234` too.

This path crosses the boundary that the rest of the security model relies on: the Docker Desktop Linux VM. Anything LM Studio does on a caller's behalf, it does on macOS, as your user.

## Issues

### 1. LM Studio MCP servers reachable from the container (highest impact)

LM Studio's API can call MCP servers in two ways, each enabled by a setting in LM Studio's Server Settings:

| Setting | What a caller on port 1234 can do |
|---|---|
| **Allow calling servers from mcp.json** | Have LM Studio run tools from the MCP servers configured in LM Studio on the host. These run on macOS as your user, outside the Docker Desktop VM, with whatever file, browser or network access they have. LM Studio only allows this when **Require Authentication** is also on, so a caller needs the API token. |
| **Allow per-request MCPs** | Supply an MCP server URL in the request, which LM Studio then connects to. The host becomes a proxy into anything it can reach, including services on the Mac's own localhost and the LAN. |

Either one lets code in any container reach macOS directly: the first for any process that has the API token, the second for any caller at all, since it doesn't need authentication. That skips the VM boundary described in [security.md](security.md#more-on-macos-docker-desktop-with-regard-to-potential-dockersock-attack-enabled-by-dood).

**Mitigation:** keep both settings **off**. They are in LM Studio's **Developer** tab, under **Server Settings**. Copilot CLI doesn't need them: it uses only the OpenAI-compatible `/v1` chat endpoint, and its own MCP servers (`mcp-config.json`) run inside the container. The LM Studio docs don't state these settings' defaults, so check them on your install. This matters most if you turn on Require Authentication (issue 2): the token then sits in `providers.json`, where any process in `dev-env` can read it.

### 2. Unauthenticated API with model management

By default, the LM Studio server requires no authentication, and its API does more than chat. It can also list, load, unload and **download** models. Any caller that can reach port 1234 could:

- unload the model in use, or load another one. On a 64 GB Mac only one copy of a ~36 GB model fits, so this can fail or stall the host.
- fill the disk with model downloads.
- use the host's GPU and memory for its own work.

**Mitigation:** enable LM Studio's "require authentication" server setting and create an API token on its Developer page. Trade-offs:

- `providers.json` can't read environment variables (`$VAR` is treated as literal text), so the token has to be written into the file as `apiKey`. The file must then stay out of git. Commit a `providers.example.json` and keep the real file untracked or outside the repo.
- The token is readable by any process inside `dev-env`. Authentication mainly stops sibling containers and, if the server were ever exposed, other machines. It doesn't stop a process that has already compromised `dev-env`.

### 3. Keep the server bound to localhost

Docker Desktop for Mac sends `host.docker.internal` traffic to services on the Mac's loopback interface, so LM Studio doesn't need to listen on the network. Turning on **Serve on Local Network** would expose the unauthenticated API (issues 1 and 2) to every device on the LAN.

**Mitigation:** leave Serve on Local Network off. Check on the Mac with:

```bash
lsof -nP -iTCP:1234 -sTCP:LISTEN   # should show 127.0.0.1:1234 only
```

Then confirm `copilot` in the container still connects.

### 4. Model-driven commands next to the Docker socket

This is the largest practical risk, although it isn't specific to port 1234. Copilot CLI runs shell commands that the model chooses, inside a container that has the Docker socket, which gives root over the Docker Desktop VM (see [security.md](security.md#the-real-problem-docker-socket-bind-mount)). Instructions hidden in repo files, issues, web pages, or MCP tool output (Context7, Playwright) can steer the model. Smaller local models generally resist this kind of steering less well than large hosted ones.

**Mitigation:**

- Keep Copilot's permission prompts on. Don't use `--allow-all-tools` or autopilot on repositories or web content you don't trust.
- Review commands that touch `docker`, `/var/run/docker.sock`, credentials, or the SSH agent before approving them.

### 5. Redirecting the endpoint

The read-only mount stops casual edits to `providers.json`, but there are other ways to point Copilot at a different server:

- `COPILOT_PROVIDERS_CONFIG` can point the CLI at another providers file.
- The `copilot-state` volume (`~/.copilot`) and the shell startup files in the container are writable.

A compromised process could use these to send your prompts and code to its own server. As with the rest of this container, the Docker socket means read-only is a guard against mistakes, not a hard boundary.

**Mitigation:** if the model's behavior or speed changes unexpectedly, check `echo $COPILOT_PROVIDERS_CONFIG` and `/model`. Keep `lms log stream --source model --filter input` handy to confirm requests are reaching LM Studio.

### 6. Lower risks

- **Plain HTTP.** Traffic runs between the Docker Desktop VM and the Mac and doesn't leave the machine. Keeping prompts and code local is a privacy gain over hosted models.
- **Model files run code-like templates.** GGUF files include chat templates that LM Studio executes (the reasoning wrapper sets template variables). Download models only from publishers you trust, and pin the repository, as the wrapper's `manifest.json` does with `unsloth/Qwen4-35B-A3B-GGUF`.

## Checklist

| Check | Where | Expected |
|---|---|---|
| Allow calling servers from mcp.json | LM Studio → Developer → Server Settings | Off |
| Allow per-request MCPs | LM Studio → Developer → Server Settings | Off |
| Serve on Local Network | LM Studio → Developer → Server Settings | Off |
| Listening address | `lsof -nP -iTCP:1234 -sTCP:LISTEN` on the Mac | `127.0.0.1:1234` only |
| Require authentication | LM Studio → Developer → Server Settings | Optional. If on, keep the token out of git (issue 2) |
| `providers.json` mount | `docker-compose.yml` | `:ro`, no secrets committed |
| Copilot tool approvals | Copilot CLI | Prompts on. No `--allow-all-tools` for untrusted content |

## References

- [LM Studio REST API quickstart](https://lmstudio.ai/docs/developer/rest/quickstart): no authentication by default, API tokens, model load/unload/download endpoints.
- [LM Studio: using MCP via the API](https://lmstudio.ai/docs/developer/core/mcp): the "Allow per-request MCPs" and "Allow calling servers from mcp.json" settings.
- [LM Studio server settings](https://lmstudio.ai/docs/developer/core/server/settings): every server setting, including that "Allow calling servers from mcp.json" requires Require Authentication.
- [Copilot CLI configuration directory](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference): `providers.json`, `COPILOT_PROVIDERS_CONFIG`, plain-text credentials.
