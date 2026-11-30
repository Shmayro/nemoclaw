#!/bin/bash
# -W: writable terminal (ttyd >= 1.7 starts read-only without it).
# -d 3: errors and warnings only; ttyd's notice level would print the
# credential (base64) in the logs on every start.
# The login comes from /run/ttyd-credential, written by the entrypoint.
TTYD_ARGS=("-p" "${TTYD_PORT:-7681}" "-W" "-d" "3")
if [ -s /run/ttyd-credential ]; then
  TTYD_ARGS+=("-c" "$(cat /run/ttyd-credential)")
fi
exec /usr/bin/ttyd "${TTYD_ARGS[@]}" /bin/bash -l
