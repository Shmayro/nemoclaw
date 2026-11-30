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
  -v nemoclaw-data:/nemoclaw-data \
  shmayro/nemoclaw
```

1. Get the generated web-terminal password (printed once, on first start):
   ```bash
   docker logs nemoclaw | grep -A3 "Web terminal login"
   ```
2. Open <http://localhost:7681>, log in as `nemoclaw` with that password.
3. Run `nemoclaw onboard` and follow the wizard: pick an agent, an inference provider and a model. A free key from [build.nvidia.com](https://build.nvidia.com) is enough to start.

Lost the password? `docker exec nemoclaw cat /nemoclaw-data/.ttyd-credentials`

## Always current, always tested

| Tag | What it is | When it changes |
|-----|------------|-----------------|
| `latest` | NemoClaw at NVIDIA's last-known-good release (what NVIDIA's own installer installs) | Within a day of a new NemoClaw release, and weekly for OS security updates |
| `0.0.145` (one per NemoClaw version) | That NemoClaw release, pinned | Rebuilt weekly for OS security updates while it is the current release, then frozen once a newer NemoClaw release becomes `latest` |
| `edge` | NemoClaw `main`, for trying fixes before they are released | Within a day of a change on `main` |

Every tag is built for **amd64 and arm64**, and each architecture is smoke-tested natively before anything is published: the container starts and turns healthy, the web terminal asks for a login and accepts the generated one, the password survives a restart, `nemoclaw` and `openshell` answer, and `nemoclaw onboard` passes all its preflight checks against a real Docker daemon. If any check fails, nothing is published, the previous image stays in place and an issue is opened here.

What is not tested automatically: a full onboarding with a live model key (it would create a sandbox and spend inference). That is checked by hand.

## Official installer or this image?

| | NVIDIA's installer (`curl \| bash`) | This image |
|-|-----------------------------------|------------|
| Installs on the host | Node.js, the NemoClaw CLI, OpenShell, shell profile changes | Nothing; everything is in the container |
| Upgrade | Re-run the installer | `docker pull shmayro/nemoclaw && docker rm -f nemoclaw` then the same `docker run` |
| Remove | `nemoclaw uninstall` | `docker rm -f nemoclaw` (plus `docker volume rm nemoclaw-data` to drop your state) |
| Access | Your shell | Browser terminal with a login, or `docker exec -it nemoclaw bash` |
| Platforms | Linux, macOS, WSL, DGX Spark/Station express installs | Linux Docker hosts, amd64 and arm64 |
| GPU / local NIM | Supported | Not set up by this image; use the official installer for local GPU inference |
| Support | NVIDIA ([Discussions](https://github.com/NVIDIA/NemoClaw/discussions), [Discord](https://discord.gg/XFpfPv9Uvx)) | Community image, issues [here](https://github.com/Shmayro/nemoclaw/issues) |

Both run the same NemoClaw: this image installs it with NVIDIA's own installer code, pinned to the release NVIDIA marks as last known good. It is not an official NVIDIA image.

## Agents and providers

Everything `nemoclaw onboard` offers works from the web terminal:

- **Agents:** OpenClaw (default), Hermes (`nemoclaw onboard --agent hermes`), LangChain Deep Agents Code (`--agent langchain-deepagents-code`).
- **Inference providers:** NVIDIA Endpoints (free key at [build.nvidia.com](https://build.nvidia.com)), OpenAI, Anthropic, Google Gemini, OpenRouter, Ollama, vLLM, and any OpenAI- or Anthropic-compatible endpoint. See [Choose an inference provider](https://docs.nvidia.com/nemoclaw/latest/user-guide/openclaw/inference/learn-and-choose/choose-inference-provider).
- **Messaging:** Telegram, Discord and Slack, offered during onboarding.

Keys can be typed in the wizard, or passed to the container so the wizard finds them:

```bash
docker run -d --name nemoclaw --network host --restart unless-stopped \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v nemoclaw-data:/nemoclaw-data \
  -e NVIDIA_API_KEY=nvapi-... \
  -e TELEGRAM_BOT_TOKEN=... \
  shmayro/nemoclaw
```

Any environment variable NemoClaw documents (`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`, `SLACK_BOT_TOKEN`, `DISCORD_BOT_TOKEN`, ...) reaches the web terminal the same way.

## Security: read this before running it

- **The Docker socket gives this container root on your host.** NemoClaw creates its sandboxes with the host's Docker, so the container needs `/var/run/docker.sock`, and anything that can use that socket can take over the machine. Run it only on a host you would give NemoClaw root on.
- **The web terminal is a root shell in that container.** It therefore has a login by default: a random password generated on first start, printed once in the logs and kept in the data volume. Set `TTYD_USER` and `TTYD_PASS` to choose your own.
- **Host networking** (`--network host`) is needed so NemoClaw reaches the OpenShell gateway on localhost; it also means port 7681 is open on every interface of the host. Do not expose it to the internet; put it behind a VPN or an authenticating reverse proxy if you need remote access.
- `TTYD_AUTH=none` turns the login off. Use it only behind a proxy that authenticates for you.
- **The login is visible to local users of the host.** ttyd receives it on its command line, so anyone who can log in to the host can read it with `ps`. On a shared host, put your own authenticating reverse proxy in front and set `TTYD_AUTH=none`, or restrict who can log in to the host. A proper fix is planned.

## Settings

| Variable | Default | Purpose |
|----------|---------|---------|
| `TTYD_USER`, `TTYD_PASS` | generated | Web-terminal login. Unset: user `nemoclaw` with a generated password |
| `TTYD_AUTH` | | `none` turns the login off (behind your own authenticating proxy only) |
| `TTYD_PORT` | `7681` | Web-terminal port |
| `SKIP_ONBOARD` | | `1` hides the "run nemoclaw onboard" reminder in the logs |
| NemoClaw variables | | Inference and messaging keys, passed through to `nemoclaw onboard` (see above) |

## Your data

The `nemoclaw-data` volume holds the container's home directory (`/nemoclaw-data/home`): NemoClaw credentials and sandbox registry, OpenShell gateway configuration, agent state, and the web-terminal password. The NemoClaw CLI itself lives in the image, so pulling a new image upgrades it while your state stays.

Upgrading from the March 2026 image: your existing volume is migrated on first start (state moved into `/nemoclaw-data/home`, the old CLI copy removed). Sandboxes created with the old NemoClaw may need `nemoclaw <name> rebuild` or a new `nemoclaw onboard`.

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
docker compose logs | grep -A3 "Web terminal login"
```

## Useful commands

```bash
nemoclaw onboard                  # set up an agent, provider and sandbox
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
docker build --build-arg NEMOCLAW_REF=main -t nemoclaw .       # NemoClaw main
tests/smoke.sh nemoclaw                                   # the same smoke test CI runs
```

## License

MIT for this repository. NemoClaw is Apache 2.0, (c) NVIDIA.
