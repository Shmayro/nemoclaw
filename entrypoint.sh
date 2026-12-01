#!/bin/bash
set -e

# NEMOCLAW_DATA (default /nemoclaw-data), HOME and the sandbox binary path.
. /usr/local/lib/nemoclaw-image/env.sh
case "${NEMOCLAW_DATA}" in
  /?*) ;;
  *) echo "NEMOCLAW_DATA must be an absolute path other than /, got '${NEMOCLAW_DATA}'." >&2; exit 1 ;;
esac
# HOME is ${NEMOCLAW_DATA}/home (env.sh): everything NemoClaw,
# OpenShell and the agents keep under $HOME (credentials, sandboxes, gateway
# config) lives in the volume as real directories (NemoClaw refuses symlinked
# state paths), while the CLI itself ships in the image, so a new image
# upgrades it.
NEMOCLAW_CONFIG_DIR="${HOME}/.nemoclaw"
TTYD_CREDENTIALS_FILE="${NEMOCLAW_DATA}/.ttyd-credentials"

mkdir -p "${HOME}"
chmod 700 "${HOME}"
for f in .bashrc .profile; do
  [ -e "${HOME}/${f}" ] || cp "/etc/skel/${f}" "${HOME}/${f}"
done

# Volumes from images built before 2026-11 kept state in <data>/.nemoclaw
# with a copy of the NemoClaw CLI in it, which froze the CLI at the first
# version a user installed. Move the state into the new HOME and drop that copy.
if [ -d "${NEMOCLAW_DATA}/.nemoclaw" ] && [ ! -e "${NEMOCLAW_CONFIG_DIR}" ]; then
  echo "Migrating NemoClaw state from an older image layout to ${NEMOCLAW_CONFIG_DIR}."
  rm -rf "${NEMOCLAW_DATA}/.nemoclaw/source"
  mv "${NEMOCLAW_DATA}/.nemoclaw" "${NEMOCLAW_CONFIG_DIR}"
  chmod 700 "${NEMOCLAW_CONFIG_DIR}"
fi
rm -f "${NEMOCLAW_DATA}/.onboarded"

# ── Any command given runs instead of the web terminal (docker run IMAGE nemoclaw --version) ──
if [ "$#" -gt 0 ]; then
  exec "$@"
fi

# ── Web terminal credentials: safe by default ──
# TTYD_PASS set: use it (TTYD_USER, default nemoclaw, only matters to scripts
# using HTTP Basic auth). TTYD_AUTH=none: no login (only behind
# your own authenticating proxy). Otherwise: generate a password on first
# start, print it once, keep it in the volume.
if [ "${TTYD_AUTH:-}" = "none" ]; then
  rm -f /run/ttyd-credential
  echo "WARNING: web terminal login disabled (TTYD_AUTH=none). Anyone who reaches port 7681 gets a root shell."
elif [ -n "${TTYD_PASS:-}" ]; then
  (umask 077; printf '%s:%s' "${TTYD_USER:-nemoclaw}" "${TTYD_PASS}" > /run/ttyd-credential)
  echo "Web login: the password from TTYD_PASS."
else
  if [ ! -s "${TTYD_CREDENTIALS_FILE}" ]; then
    generated_pass="$(python3 -c 'import secrets; print(secrets.token_urlsafe(18))')"
    (umask 077; printf 'nemoclaw:%s' "${generated_pass}" > "${TTYD_CREDENTIALS_FILE}")
    echo "============================================"
    echo "Web login password (generated, shown only once):"
    echo "  password: ${generated_pass}"
    echo ""
    echo "Saved in the data volume. To see it again:"
    echo "  docker exec nemoclaw cat ${TTYD_CREDENTIALS_FILE}"
    echo "To choose your own, set TTYD_PASS."
    echo "============================================"
    unset generated_pass
  else
    echo "Web login: password kept in the data directory"
    echo "  (docker exec nemoclaw cat ${TTYD_CREDENTIALS_FILE})"
  fi
  (umask 077; cp "${TTYD_CREDENTIALS_FILE}" /run/ttyd-credential)
fi

# ── Start supervisord (manages ttyd) first so users can debug via web terminal ──
/usr/bin/supervisord -c /etc/supervisor/conf.d/supervisord.conf &
SUPERVISOR_PID=$!

# ── Graceful shutdown: forward SIGTERM to supervisord ──
trap 'kill $SUPERVISOR_PID; wait $SUPERVISOR_PID; exit 0' SIGTERM SIGINT

# ── Check Docker socket is mounted ──
if [ ! -S /var/run/docker.sock ]; then
  echo "============================================"
  echo "WARNING: Docker socket not found."
  echo "NemoClaw runs its sandboxes on the host Docker."
  echo ""
  echo "Usage:"
  echo "  docker run -d --network host \\"
  echo "    -v /var/run/docker.sock:/var/run/docker.sock \\"
  echo "    -v ${NEMOCLAW_DATA}:${NEMOCLAW_DATA} \\"
  echo "    --name nemoclaw shmayro/nemoclaw"
  echo ""
  echo "Web terminal is still available at http://localhost:7681"
  echo "============================================"
else
  echo "Docker socket detected."
fi

# ── Sandbox files the host Docker must see ──
# OpenShell runs each sandbox as a host container and bind-mounts files into
# it (its supervisor binary, TLS client files, tokens) by the path they have
# here, which the host Docker resolves on the host. So the data directory must
# be mounted at the same path on both sides (-v /nemoclaw-data:/nemoclaw-data,
# or the NEMOCLAW_DATA path)
# and the supervisor binary must live in it.
mkdir -p "${NEMOCLAW_DATA}/bin"
cmp -s /usr/local/bin/openshell-sandbox "${NEMOCLAW_OPENSHELL_SANDBOX_BIN}" \
  || cp -f /usr/local/bin/openshell-sandbox "${NEMOCLAW_OPENSHELL_SANDBOX_BIN}"
if [ -S /var/run/docker.sock ] && [ "$(nemoclaw-firstrun check-mount)" = mismatch ]; then
  echo "============================================"
  echo "WARNING: ${NEMOCLAW_DATA} is not mounted from the same path on the host."
  echo "NemoClaw's sandboxes cannot start this way. Run the container with:"
  echo "  -v ${NEMOCLAW_DATA}:${NEMOCLAW_DATA}"
  echo "(a host directory at the same path, instead of a named volume)."
  echo "Moving from a named volume: see 'Your data' in the README."
  echo "============================================"
fi

# ── First run ──
# NEMOCLAW_AGENT or NEMOCLAW_PROVIDER set: onboard now from the container
# env, in the background (docker logs show the progress). Otherwise the web
# terminal walks the user through it on the first session.
firstrun_status="$(nemoclaw-firstrun status)"
if [ "${firstrun_status}" = onboarded ]; then
  [ -S /var/run/docker.sock ] && nemoclaw-firstrun gateway &
  echo "============================================"
  echo "NemoClaw is ready: http://localhost:${TTYD_PORT:-7681}  (or: docker exec -it nemoclaw bash)"
  echo "  nemoclaw list                 # your sandboxes"
  echo "  nemoclaw <name> connect       # open one"
  echo "============================================"
elif [ -n "${NEMOCLAW_AGENT:-}${NEMOCLAW_PROVIDER:-}" ] && [ -S /var/run/docker.sock ]; then
  nemoclaw-firstrun auto &
else
  # A gateway left by an unfinished onboarding is started again too.
  [ -S /var/run/docker.sock ] && nemoclaw-firstrun gateway &
fi
if [ "${firstrun_status}" != onboarded ] && [ -z "${NEMOCLAW_AGENT:-}${NEMOCLAW_PROVIDER:-}" ] \
  && [ "${SKIP_ONBOARD:-}" != "1" ]; then
  echo "============================================"
  echo "NemoClaw needs a first setup: open http://localhost:${TTYD_PORT:-7681}"
  echo "and answer a few questions (agent, provider, API key)."
  echo "Or skip them: docker run ... -e NEMOCLAW_AGENT=openclaw -e NVIDIA_API_KEY=nvapi-..."
  echo "============================================"
fi

# ── Keep container alive ──
wait $SUPERVISOR_PID
