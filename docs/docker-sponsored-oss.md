# Docker-Sponsored Open Source: application answers

Prepared 2026-12-01 for the maintainer to submit. The form is an Airtable page
(<https://www.docker.com/community/open-source/application/>, "Apply to DSOS
Program"); submitting it accepts Docker's program terms, so the maintainer
submits it, not an automation. The form's exact questions could not be read
without a browser: map the answers below onto its fields.

## What the program gives

- A "Docker-Sponsored Open Source" badge and better placement in Docker Hub search.
- No pull rate limit for anyone pulling the image, and unlimited egress.
- Pull analytics (by tag, digest, country, cloud, client), Docker Scout on up to 100 repositories.
- A one-year Docker Team subscription for core contributors.
- Valid one year, renewable while the project still qualifies.

## Eligibility, checked against this project

| Requirement (Docker's wording, shortened) | This project |
|---|---|
| Shared in public repositories on Docker Hub, source publicly accessible | `shmayro/nemoclaw` is public on Docker Hub; source at <https://github.com/Shmayro/nemoclaw> |
| Meets the Open Source Initiative definition | MIT licence (this repository); NemoClaw itself is Apache 2.0 |
| Active development: image updates pushed within the past 6 months | Rebuilt by CI daily when NemoClaw changes and weekly for base-image security updates (since 2026-11-30) |
| No pathway to commercialisation | None: no paid tier, no services, no donations set up |

Two points the program pages do not settle; the reviewers decide them:

- **Personal namespace.** The benefits are described for Docker Hub
  organisations (owners, editors, a Team subscription). `shmayro` is a personal
  namespace. If they require an organisation, the options are to create one
  (for example `nemoclaw-docker`) and publish there too, keeping `shmayro/nemoclaw`
  as it is.
- **Packaging someone else's project.** The program speaks of "project leads and
  core project committers". This repository is its own project (the image, its
  login proxy, first-run wizard and tested pipeline), built on NVIDIA's NemoClaw;
  it is not affiliated with NVIDIA. The answers say so plainly.

## Answers

**Project name:** NemoClaw in Docker

**Docker Hub namespace / repository:** `shmayro` / <https://hub.docker.com/r/shmayro/nemoclaw>

**Source repository:** <https://github.com/Shmayro/nemoclaw>

**Licence:** MIT (OSI-approved)

**Project website:** <https://github.com/Shmayro/nemoclaw#readme>

**Short description (one line):**
NVIDIA NemoClaw in one docker run: web terminal with login, rebuilt and tested on every NemoClaw release.

**Description of the project:**
NemoClaw is NVIDIA's open-source (Apache 2.0) stack for running AI agents
(OpenClaw, Hermes, LangChain Deep Agents) inside OpenShell sandboxes. Its
official installer changes the host (Node.js, CLI, shell profile). This project
packages it as a single container image so anyone with a Linux Docker host can
run it with one `docker run`: a browser terminal behind a generated login, a
guided first run (agent, inference provider, key) or a zero-question start from
environment variables, and its state in one host directory. It is an independent
community project, not affiliated with NVIDIA.

**Project activity:**
- Docker Hub: 7,751 pulls (2026-12-01), registered 2026-03-21.
- CI pipeline (GitHub Actions) checks NemoClaw daily, rebuilds when upstream
  moved and weekly without cache for base-image security; each architecture
  (amd64, arm64) is smoke-tested natively before any tag moves; a failure
  publishes nothing and opens an issue.
- Tags: `latest` (NVIDIA's last-known-good release), one tag per NemoClaw
  version, `edge` (NemoClaw's default branch). Mirrored on ghcr.io/shmayro/nemoclaw.
- Templates for Unraid, CasaOS, Umbrel, Coolify and TrueNAS in the repository.

**Commercialisation:** None. No paid tier, no hosted service, no support
contracts; the project does not seek a profit.

**Maintainers / core committers:** Shmayro (GitHub: Shmayro, Docker Hub: shmayro)

**Why join the program:**
Most users run the image on home servers and small hosts behind a shared IP,
where Docker Hub's anonymous pull limit breaks the daily `latest` refresh and
first installs. Removing the limit and the sponsored badge would help users
find the tested image among the 58 NemoClaw images on Docker Hub, and the pull
analytics would show which architectures and tags to keep testing.

## Before submitting

- Fill the contact fields with the maintainer's own details (not written here).
- Check the pull count on Docker Hub on the day and update it above.
- If the form asks for an organisation namespace, decide on creating one first.
