# NemoClaw in Docker

**NVIDIA NemoClaw in one `docker run`: a web terminal with a login, the current NemoClaw CLI, rebuilt and tested every time NVIDIA ships a release.**

[![Built from NemoClaw](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FShmayro%2Fnemoclaw%2Fbadges%2Fnemoclaw.json)](https://github.com/NVIDIA/NemoClaw/releases)
[![Tested](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FShmayro%2Fnemoclaw%2Fbadges%2Ftested.json)](https://github.com/Shmayro/nemoclaw/actions/workflows/docker-publish.yml)
[![Docker Pulls](https://img.shields.io/docker/pulls/shmayro/nemoclaw)](https://hub.docker.com/r/shmayro/nemoclaw)
![Platforms](https://img.shields.io/badge/platforms-amd64%20%7C%20arm64-blue)

[NemoClaw](https://github.com/NVIDIA/NemoClaw) is NVIDIA's open-source stack for running AI agents (OpenClaw, Hermes, LangChain Deep Agents) inside [OpenShell](https://github.com/NVIDIA/OpenShell) sandboxes, with guided onboarding, managed inference and network policy. This image gives you its CLI, OpenShell and a browser terminal, so you can set it up on any Docker host without installing Node.js or touching the host's packages.

## Quick start

```bash
docker run -d --name nemoclaw --network host --restart unless-stopped \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v /nemoclaw-data:/nemoclaw-data \
  shmayro/nemoclaw
```

1. Get the generated web-terminal password (printed once, on first start):
   ```bash
   docker logs nemoclaw | grep -A1 "Web login password"
   ```
2. Open <http://localhost:7681> and enter that password on the login page. One login covers the terminal and the agent dashboards; tick "Remember this browser" to stay logged in for 30 days.
3. Answer the first-run questions: which agent, which inference provider, your API key. A free key from [build.nvidia.com](https://build.nvidia.com) is enough. The image then builds your first agent sandbox (5 to 15 minutes the first time) and tells you how to talk to it.

Lost the password? `docker exec nemoclaw cat /nemoclaw-data/.ttyd-credentials`

The same image is on GitHub's registry: `ghcr.io/shmayro/nemoclaw` (same tags, same digests).

**Unraid, CasaOS, Umbrel, Coolify, TrueNAS:** ready-made templates in [`templates/`](templates).

### After the questions

When the sandbox is ready, the terminal shows two ways to use your agent and offers to start the first one:

- **Chat in the terminal:** `nemoclaw launch <name>`, with the sandbox name the terminal prints: `my-assistant` for OpenClaw, `hermes` for Hermes, `deepagents-code` for Deep Agents (answer `Y` at the end of the first run and it starts by itself). Type `/quit` to come back to the shell (it works in all three agents).
- **Open its dashboard in your browser** (OpenClaw and Hermes): the terminal prints a link such as `http://192.168.1.18:7682/#token=...`. Port 7682 shares the terminal's login, so you are already logged in; the link carries the dashboard's own key, so keep it private. Get it again any time with `nemoclaw-firstrun hint`.

The link uses this host's LAN address; set `NEMOCLAW_HOST` (for example `-e NEMOCLAW_HOST=nas.local`) if you reach it by another name. A second sandbox's dashboard is on 7683, and so on. Every later web-terminal session starts with a one-line reminder of both commands.

### Or skip the questions

Give the agent and a key when you start the container, and it onboards on its own; follow it with `docker logs -f nemoclaw`:

```bash
docker run -d --name nemoclaw --network host --restart unless-stopped \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v /nemoclaw-data:/nemoclaw-data \
  -e NEMOCLAW_AGENT=openclaw \
  -e NVIDIA_API_KEY=nvapi-... \
  shmayro/nemoclaw
```

`NEMOCLAW_AGENT` is `openclaw`, `hermes` or `langchain-deepagents-code`. The provider follows from the key you pass (`NVIDIA_API_KEY`, `OPENROUTER_API_KEY`, `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`), or set `NEMOCLAW_PROVIDER` (`build`, `openrouter`, `openai`, `anthropic`, `gemini`, `ollama`) and optionally `NEMOCLAW_MODEL`. It runs once: when a sandbox exists, the container just starts.

### Why `/nemoclaw-data` on both sides

NemoClaw's sandboxes are containers on your host's Docker, and OpenShell mounts files from the data directory into them by path. The host's Docker resolves those paths on the host, so the data directory must exist at the same path there: `-v /nemoclaw-data:/nemoclaw-data`, not a named volume. With a named volume the web terminal works but sandboxes cannot start, and the image says so in the logs and in the terminal.

Another path works the same way, as long as it is the same on both sides and given in `NEMOCLAW_DATA`. Use this where the root of the host is not the place for app data (Unraid keeps it in RAM, TrueNAS makes it read-only):

```bash
docker run -d --name nemoclaw --network host --restart unless-stopped \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -e NEMOCLAW_DATA=/mnt/user/appdata/nemoclaw \
  -v /mnt/user/appdata/nemoclaw:/mnt/user/appdata/nemoclaw \
  shmayro/nemoclaw
```

## Always current, always tested

| Tag | What it is | When it changes |
|-----|------------|-----------------|
| `latest` | NemoClaw at NVIDIA's last-known-good release (what NVIDIA's own installer installs) | Within a day of a new NemoClaw release, and weekly for OS security updates |
| `0.0.145` (one per NemoClaw version) | That NemoClaw release, pinned | Rebuilt weekly for OS security updates while it is the current release, then frozen once a newer NemoClaw release becomes `latest` |
| `edge` | NemoClaw's `v0` branch (the line stable releases come from), for trying fixes before they are released | Within a day of a change on `v0` |

Every tag is built for **amd64 and arm64**, and each architecture is smoke-tested natively before anything is published: the container starts and turns healthy, the web terminal asks for a login and accepts the generated one, the password survives a restart, `nemoclaw` and `openshell` answer, and `nemoclaw onboard` passes all its preflight checks against a real Docker daemon. If any check fails, nothing is published, the previous image stays in place and an issue is opened here.

What is not tested automatically: a full onboarding with a live model key (it would create a sandbox and spend inference). That is checked by hand: OpenClaw and Hermes with NVIDIA Endpoints, and OpenClaw with Ollama on the host, onboarded and answering, including after a container restart (last run 2026-12-01, NemoClaw v0.0.145); LangChain Deep Agents Code with NVIDIA Endpoints, through the guided first run and the zero-question start, answering in `nemoclaw launch` and after a container restart (last run 2026-12-03, NemoClaw v0.0.145).

## Official installer or this image?

| | NVIDIA's installer (`curl \| bash`) | This image |
|-|-----------------------------------|------------|
| Installs on the host | Node.js, the NemoClaw CLI, OpenShell, shell profile changes | Nothing; everything is in the container |
| Upgrade | Re-run the installer | `docker pull shmayro/nemoclaw && docker rm -f nemoclaw` then the same `docker run` |
| Remove | `nemoclaw uninstall` | `nemoclaw <name> destroy` for each sandbox, `docker rm -f nemoclaw`, then `sudo rm -rf /nemoclaw-data` to drop your state |
| Access | Your shell | Browser terminal with a login, or `docker exec -it nemoclaw bash` |
| Platforms | Linux, macOS, WSL, DGX Spark/Station express installs | Linux Docker hosts, amd64 and arm64 |
| GPU / local NIM | Supported | Not set up by this image; use the official installer for local GPU inference |
| Support | NVIDIA ([Discussions](https://github.com/NVIDIA/NemoClaw/discussions), [Discord](https://discord.gg/XFpfPv9Uvx)) | Community image, issues [here](https://github.com/Shmayro/nemoclaw/issues) |

Both run the same NemoClaw: this image installs it with NVIDIA's own installer code, pinned to the release NVIDIA marks as last known good. It is not an official NVIDIA image.

## Agents and providers

The first-run questions cover the common choices:

- **Agents:** OpenClaw (default), Hermes, LangChain Deep Agents Code.
- **Inference providers:** NVIDIA Endpoints (free key at [build.nvidia.com](https://build.nvidia.com)), OpenRouter, OpenAI, and Ollama when it runs on the same host (offered only when the image finds it at `localhost:11434`; pick one of its installed models, ideally one with tool calling).

"Something else" in the provider question opens NemoClaw's full wizard (`nemoclaw onboard`), which also offers Anthropic, Google Gemini, vLLM and any OpenAI- or Anthropic-compatible endpoint. See [Choose an inference provider](https://docs.nvidia.com/nemoclaw/latest/user-guide/openclaw/inference/learn-and-choose/choose-inference-provider). Run `nemoclaw onboard` at any time to add another agent or change provider, and `nemoclaw-firstrun` to answer the short questions again.

- **Ollama:** NemoClaw's own Ollama option installs and manages a local Ollama, which cannot work inside this container. The first-run questions use your running Ollama through its OpenAI-compatible API instead. Ollama elsewhere on your network: set `NEMOCLAW_OLLAMA_URL=http://host:11434`.
- **Messaging:** Telegram, Discord and Slack are offered by `nemoclaw onboard`; with the short questions or the zero-question start, pass their tokens (`TELEGRAM_BOT_TOKEN`, ...) to the container and NemoClaw picks them up.

Keys can be typed in the terminal (hidden), or passed to the container. Any environment variable NemoClaw documents (`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`, `SLACK_BOT_TOKEN`, `DISCORD_BOT_TOKEN`, ...) reaches the web terminal and the first run. NemoClaw stores the keys it uses in its own credential store in the data directory.

## Security: read this before running it

- **The Docker socket gives this container root on your host.** NemoClaw creates its sandboxes with the host's Docker, so the container needs `/var/run/docker.sock`, and anything that can use that socket can take over the machine. Run it only on a host you would give NemoClaw root on.
- **The web terminal is a root shell in that container.** It therefore has a login by default: a random password generated on first start, printed once in the logs and kept in the data directory. Set `TTYD_USER` and `TTYD_PASS` to choose your own. The login is checked by a small proxy in the image; the terminal itself listens only on a socket inside the container, so the password never appears on a command line (`ps` on the host does not show it).
- **Host networking** (`--network host`) is needed so NemoClaw reaches the OpenShell gateway on localhost; it also means ports 7681 (terminal) and 7682 and up (one per agent dashboard) are open on every interface of the host, all behind the login. Do not expose it to the internet; put it behind a VPN or an authenticating reverse proxy if you need remote access.
- `TTYD_AUTH=none` turns the login off. Use it only behind a proxy that authenticates for you.
- **`/nemoclaw-data` on the host holds your keys and agent state.** It is created by Docker, owned by root; keep it that way.

## Settings

| Variable | Default | Purpose |
|----------|---------|---------|
| `TTYD_PASS` (and `TTYD_USER`) | generated | Web login password; unset, one is generated. `TTYD_USER` (default `nemoclaw`) is only for scripts using HTTP Basic auth |
| `TTYD_AUTH` | | `none` turns the login off (behind your own authenticating proxy only) |
| `TTYD_PORT` | `7681` | Web-terminal port |
| `NEMOCLAW_DATA` | `/nemoclaw-data` | Data directory; mount it at the same path on the host (see "Why `/nemoclaw-data` on both sides") |
| `NEMOCLAW_AGENT` | | Set (with a key) to onboard on first start without questions: `openclaw`, `hermes`, `langchain-deepagents-code` |
| `NEMOCLAW_PROVIDER`, `NEMOCLAW_MODEL` | from the key | Provider and model for that start: `build` (NVIDIA), `openrouter`, `openai`, `anthropic`, `gemini`, `ollama` |
| `NEMOCLAW_SANDBOX_NAME` | by agent: `my-assistant` (OpenClaw), `hermes`, `deepagents-code` | Name of the first sandbox |
| `NEMOCLAW_OLLAMA_URL` | `http://127.0.0.1:11434` | Where the first run looks for Ollama |
| `DASHBOARD_PORT` | `7682` (terminal port + 1) | First dashboard port behind the login; each further sandbox takes the next one |
| `NEMOCLAW_DASHBOARDS` | | `off` turns the dashboard ports off |
| `NEMOCLAW_HOST` | this host's LAN address | Host name used in the printed dashboard link |
| `SKIP_ONBOARD` | | `1` hides the first-setup reminder in the logs |
| NemoClaw variables | | Inference and messaging keys, passed through to onboarding (see above) |

## Your data

`/nemoclaw-data` (or your `NEMOCLAW_DATA`) holds the container's home directory (`home/` in it): NemoClaw credentials and sandbox registry, OpenShell gateway configuration, agent state, and the web-terminal password. The NemoClaw CLI itself lives in the image, so pulling a new image upgrades it while your state stays. The sandboxes themselves are containers on your host's Docker (`docker ps` shows them as `openshell-...`); after a restart of this container, the image starts NemoClaw's gateway again and they reconnect within a minute.

Coming from a named volume (`-v nemoclaw-data:/nemoclaw-data`, the README before December 2026): copy it to the host directory once, then start the container with `-v /nemoclaw-data:/nemoclaw-data`:

```bash
docker rm -f nemoclaw
docker run --rm -v nemoclaw-data:/from -v /nemoclaw-data:/to alpine cp -a /from/. /to/
```

Upgrading from the March 2026 image: your existing data is migrated on first start (state moved into `/nemoclaw-data/home`, the old CLI copy removed). Sandboxes created with the old NemoClaw may need `nemoclaw <name> rebuild` or a new `nemoclaw onboard`.

## Requirements

| | Minimum | Recommended |
|-|---------|-------------|
| Host | Linux with Docker 24+ | |
| CPU | amd64 or arm64, 4 cores | 8 cores |
| RAM | 8 GB | 16 GB |
| Disk | 25 GB free | 40 GB |

## Docker Compose

```bash
git clone https://github.com/Shmayro/nemoclaw.git && cd nemoclaw
docker compose up -d
docker compose logs | grep -A1 "Web login password"
# or without questions: NEMOCLAW_AGENT=openclaw NVIDIA_API_KEY=nvapi-... docker compose up -d
```

## Useful commands

```bash
nemoclaw-firstrun                 # the short first-run questions again
nemoclaw onboard                  # NemoClaw's full wizard: another agent, provider or sandbox
nemoclaw list                     # your sandboxes
nemoclaw <name> connect           # shell into a sandbox
nemoclaw <name> status            # health of one sandbox
nemoclaw <name> logs --follow     # sandbox logs
nemoclaw help                     # everything else
```

Full reference: [NemoClaw CLI commands](https://docs.nvidia.com/nemoclaw/latest/user-guide/openclaw/reference/commands).

## Build it yourself

```bash
docker build -t nemoclaw .                                 # NVIDIA's last-known-good release
docker build --build-arg NEMOCLAW_REF=v0.0.145 -t nemoclaw .   # a given release
docker build --build-arg NEMOCLAW_REF=v0 -t nemoclaw .         # NemoClaw's v0 branch (edge)
tests/smoke.sh nemoclaw                                   # the same smoke test CI runs
```

## License

MIT for this repository. NemoClaw is Apache 2.0, (c) NVIDIA.
