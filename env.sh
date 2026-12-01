# Sourced, never run: the paths that follow from the data directory.
#
# NEMOCLAW_DATA (default /nemoclaw-data) must be a host directory mounted at
# the same path in the container: OpenShell's sandboxes are host containers
# that mount files from it by path. Platforms that keep app data elsewhere
# (Unraid /mnt/user/appdata, TrueNAS /mnt/<pool>, Umbrel's app-data) set it to
# that path on both sides. HOME and the sandbox supervisor binary follow it,
# unless they were set explicitly.
#
# Sourced by the entrypoint and every bash in the image (BASH_ENV,
# /etc/profile.d, /etc/bash.bashrc), so `docker exec -it nemoclaw bash` gets
# the same HOME as the web terminal.
NEMOCLAW_DATA="${NEMOCLAW_DATA:-/nemoclaw-data}"
[ "${NEMOCLAW_DATA}" = / ] || NEMOCLAW_DATA="${NEMOCLAW_DATA%/}"
if [ "${NEMOCLAW_DATA}" != /nemoclaw-data ]; then
  [ "${HOME:-}" = /nemoclaw-data/home ] && HOME="${NEMOCLAW_DATA}/home"
  [ "${NEMOCLAW_OPENSHELL_SANDBOX_BIN:-}" = /nemoclaw-data/bin/openshell-sandbox ] \
    && NEMOCLAW_OPENSHELL_SANDBOX_BIN="${NEMOCLAW_DATA}/bin/openshell-sandbox"
fi
export NEMOCLAW_DATA HOME NEMOCLAW_OPENSHELL_SANDBOX_BIN
