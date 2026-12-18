FROM ubuntu:24.04

LABEL maintainer="shmayro"
LABEL org.opencontainers.image.source="https://github.com/shmayro/nemoclaw"
LABEL org.opencontainers.image.description="NVIDIA NemoClaw in one docker run: web terminal with a login, rebuilt and tested on every NemoClaw release"

ENV DEBIAN_FRONTEND=noninteractive
ENV PATH="/root/.local/bin:${PATH}"

# ── System packages ──
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    git \
    ca-certificates \
    gnupg \
    lsb-release \
    supervisor \
    python3 \
    openssh-client \
    binutils \
    iproute2 \
    lsof \
    procps \
    && rm -rf /var/lib/apt/lists/*

# ── Docker CLI only (uses host Docker via mounted socket) ──
RUN install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
    && chmod a+r /etc/apt/keyrings/docker.asc \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
       https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
       > /etc/apt/sources.list.d/docker.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends docker-ce-cli \
    && rm -rf /var/lib/apt/lists/*

# ── Node.js 22.x ──
RUN curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/*

# ── ttyd (web terminal) ──
ARG TTYD_VERSION=1.7.7
RUN case "$(dpkg --print-architecture)" in \
      amd64) TTYD_ARCH=x86_64 ;; \
      arm64) TTYD_ARCH=aarch64 ;; \
      *) echo "unsupported architecture" >&2; exit 1 ;; \
    esac \
    && curl -fsSL -o /usr/bin/ttyd \
      "https://github.com/tsl0922/ttyd/releases/download/${TTYD_VERSION}/ttyd.${TTYD_ARCH}" \
    && chmod +x /usr/bin/ttyd

# ── NemoClaw + OpenShell CLI ──
# NEMOCLAW_REF: `lkg` (NVIDIA's last known good, what the official installer
# installs), a release tag such as v0.0.145, or a branch or commit (edge builds the
# commit of NVIDIA's default branch).
# The CLI lives in the image (/opt/nemoclaw), so a new image upgrades it;
# only state (credentials, sandboxes, gateway config) lives in the volume.
ARG NEMOCLAW_REF=lkg
COPY install-nemoclaw.sh /usr/local/lib/install-nemoclaw.sh
RUN bash /usr/local/lib/install-nemoclaw.sh && rm -rf /root/.npm /tmp/*

# ── Configuration ──
# The data directory: a host directory mounted at the same path in the
# container. NEMOCLAW_DATA moves it (Unraid, TrueNAS, Umbrel); env.sh then
# moves HOME and the sandbox binary with it.
ENV NEMOCLAW_DATA=/nemoclaw-data
# HOME in the data directory: NemoClaw, OpenShell and agent state persist across upgrades.
ENV HOME=/nemoclaw-data/home
# Node prints an ExperimentalWarning (SQLite) on every nemoclaw call otherwise.
ENV NODE_NO_WARNINGS=1
# Sandboxes are host containers: OpenShell mounts its supervisor binary into
# them from the host, so it must sit in the data directory, which is mounted
# at the same path on the host (the entrypoint copies it there).
ENV NEMOCLAW_OPENSHELL_SANDBOX_BIN=/nemoclaw-data/bin/openshell-sandbox
RUN mkdir -p /nemoclaw-data /var/log/supervisor
# Every bash (scripts, `docker exec ... bash -c`, login and interactive shells)
# derives its paths from NEMOCLAW_DATA.
COPY env.sh /usr/local/lib/nemoclaw-image/env.sh
ENV BASH_ENV=/usr/local/lib/nemoclaw-image/env.sh
RUN ln -s /usr/local/lib/nemoclaw-image/env.sh /etc/profile.d/00-nemoclaw-data.sh \
    && sed -i '1i . /usr/local/lib/nemoclaw-image/env.sh' /etc/bash.bashrc
# `docker exec nemoclaw openshell ...` runs no shell: a bash wrapper ahead of
# it in PATH gives it those paths too (the nemoclaw command already is one).
RUN printf '#!/bin/bash\nexec /usr/local/bin/openshell "$@"\n' > /root/.local/bin/openshell \
    && chmod 755 /root/.local/bin/openshell

COPY supervisord.conf /etc/supervisor/conf.d/supervisord.conf
COPY ttyd-wrapper.sh /usr/bin/ttyd-wrapper.sh
COPY auth-proxy.py render-events.py /usr/local/lib/nemoclaw-image/
COPY nemoclaw-firstrun nemoclaw-terminal /usr/local/bin/
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh /usr/bin/ttyd-wrapper.sh \
      /usr/local/bin/nemoclaw-firstrun /usr/local/bin/nemoclaw-terminal

# 7681 web terminal, 7682 the first agent dashboard (both behind the login proxy)
EXPOSE 7681 7682

# Healthy when ttyd answers on its socket and the login proxy answers on the
# port (401 with the login on, 200 with TTYD_AUTH=none).
HEALTHCHECK --interval=30s --timeout=5s --retries=3 \
    CMD curl -sf -o /dev/null --unix-socket /run/ttyd/ttyd.sock http://localhost/ \
     && curl -so /dev/null -w '%{http_code}' http://localhost:${TTYD_PORT:-7681} | grep -qE '^(200|401)$' || exit 1

STOPSIGNAL SIGTERM

ENTRYPOINT ["/entrypoint.sh"]
