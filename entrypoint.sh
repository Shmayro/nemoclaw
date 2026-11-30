#!/bin/bash
set -e

NEMOCLAW_DATA="/nemoclaw-data"
# HOME is /nemoclaw-data/home (set in the Dockerfile): everything NemoClaw,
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

# Volumes from images built before 2026-11 kept state in /nemoclaw-data/.nemoclaw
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
# TTYD_USER/TTYD_PASS set: use them. TTYD_AUTH=none: no login (only behind
# your own authenticating proxy). Otherwise: generate a password on first
# start, print it once, keep it in the volume.
if [ "${TTYD_AUTH:-}" = "none" ]; then
  rm -f /run/ttyd-credential
  echo "WARNING: web terminal login disabled (TTYD_AUTH=none). Anyone who reaches port 7681 gets a root shell."
elif [ -n "${TTYD_USER:-}" ] && [ -n "${TTYD_PASS:-}" ]; then
  printf '%s:%s' "${TTYD_USER}" "${TTYD_PASS}" > /run/ttyd-credential
  echo "Web terminal login: user '${TTYD_USER}' with the password from TTYD_PASS."
else
  if [ ! -s "${TTYD_CREDENTIALS_FILE}" ]; then
    generated_pass="$(python3 -c 'import secrets; print(secrets.token_urlsafe(18))')"
    (umask 077; printf 'nemoclaw:%s' "${generated_pass}" > "${TTYD_CREDENTIALS_FILE}")
    echo "============================================"
    echo "Web terminal login (generated, shown only once):"
    echo "  user:     nemoclaw"
    echo "  password: ${generated_pass}"
    echo ""
    echo "Saved in the data volume. To see it again:"
    echo "  docker exec nemoclaw cat ${TTYD_CREDENTIALS_FILE}"
    echo "To choose your own, set TTYD_USER and TTYD_PASS."
    echo "============================================"
    unset generated_pass
  else
    echo "Web terminal login: user 'nemoclaw', password kept in the data volume"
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
  echo "    -v nemoclaw-data:/nemoclaw-data \\"
  echo "    --name nemoclaw shmayro/nemoclaw"
  echo ""
  echo "Web terminal is still available at http://localhost:7681"
  echo "============================================"
else
  echo "Docker socket detected."
fi

# ── Inference keys: passed to the web terminal's environment, read by `nemoclaw onboard` ──
if [ -z "${NVIDIA_API_KEY:-}${OPENROUTER_API_KEY:-}${OPENAI_API_KEY:-}${ANTHROPIC_API_KEY:-}${GEMINI_API_KEY:-}" ]; then
  echo "============================================"
  echo "No inference API key provided."
  echo ""
  echo "  NVIDIA (free):  -e NVIDIA_API_KEY=nvapi-...   (https://build.nvidia.com)"
  echo "  OpenAI:         -e OPENAI_API_KEY=sk-..."
  echo "  OpenRouter, Anthropic, Gemini, Ollama and others are offered by 'nemoclaw onboard'."
  echo "============================================"
fi

# ── Onboarding status ──
if [ -s "${NEMOCLAW_CONFIG_DIR}/sandboxes.json" ]; then
  echo "============================================"
  echo "NemoClaw is ready: http://localhost:7681  (or: docker exec -it nemoclaw bash)"
  echo "  nemoclaw list                 # your sandboxes"
  echo "  nemoclaw <name> connect       # open one"
  echo "============================================"
elif [ "${SKIP_ONBOARD:-}" != "1" ]; then
  echo "============================================"
  echo "NemoClaw needs initial setup."
  echo "Open http://localhost:7681 and run:"
  echo "  nemoclaw onboard"
  echo "============================================"
fi

# ── Keep container alive ──
wait $SUPERVISOR_PID
