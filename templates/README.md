# Templates for home-server platforms

Ready-made definitions of the same container for each platform. They all have
the same requirements:

- **Host networking** and the **Docker socket**: NemoClaw creates its sandboxes
  as containers on the host's Docker and reaches its gateway on localhost. The
  socket gives the app root on the host.
- **A host folder mounted at the same path inside the container**, never a
  named volume: sandboxes mount files from it by path. `/nemoclaw-data` by
  default; on platforms that keep app data elsewhere, the template sets
  `NEMOCLAW_DATA` to that path and mounts it on both sides.
- **Ports** 7681 (login page and web terminal) and 7682 and up (agent
  dashboards), behind the same login.
- **Password**: printed once in the container logs on first start, and kept in
  `<data folder>/.ttyd-credentials`.
- **At least 8 GB RAM and 25 GB free disk.**
- Optional **zero-question start**: `NEMOCLAW_AGENT` (`openclaw`, `hermes`,
  `langchain-deepagents-code`) plus a provider key (`NVIDIA_API_KEY`, ...).

| Platform | File | Data folder | How to install |
|---|---|---|---|
| Unraid | [`unraid/nemoclaw.xml`](unraid/nemoclaw.xml) | `/mnt/user/appdata/nemoclaw` | Docker tab, Add Container, Template: paste the file's raw URL into *Template repositories* (Docker tab, bottom), or wait for Community Apps |
| CasaOS | [`casaos/docker-compose.yml`](casaos/docker-compose.yml) | `/DATA/AppData/nemoclaw` | App Store, Custom Install, Import, paste the file |
| Umbrel | [`umbrel/`](umbrel), published as the community app store [Shmayro/umbrel-apps](https://github.com/Shmayro/umbrel-apps) | `app-data/shmayro-nemoclaw/data` | App Store, Community App Stores, add `https://github.com/Shmayro/umbrel-apps` |
| Coolify | [`coolify/docker-compose.yml`](coolify/docker-compose.yml) | `/nemoclaw-data` | New resource, Docker Compose Empty, paste the file |
| TrueNAS SCALE 24.10+ | [`truenas/docker-compose.yml`](truenas/docker-compose.yml) | a dataset, e.g. `/mnt/tank/nemoclaw` | Apps, Discover Apps, Custom App, Install via YAML; replace the dataset path first |

Umbrel's official App Store does not accept apps that mount the Docker socket,
so NemoClaw is offered there as a community app store,
[Shmayro/umbrel-apps](https://github.com/Shmayro/umbrel-apps), which holds the
contents of `umbrel/`.

## Versions

The CasaOS and Umbrel apps pin the image to a NemoClaw release (`shmayro/nemoclaw:X.Y.Z`).
After each fully passing publish of `latest`, the publish workflow bumps their image
tag and app version (plus CasaOS `update_at` and release notes) to that release,
commits it here, and syncs `umbrel/` to Shmayro/umbrel-apps
([`.github/scripts/stores.sh`](../.github/scripts/stores.sh)); the stores then offer
the update. Do not edit those fields by hand. Unraid, Coolify and TrueNAS follow
`latest` and carry no version: Community Apps reads the Unraid XML straight from this
repository.

`nemoclaw.png` / `nemoclaw.svg` is the app icon.
