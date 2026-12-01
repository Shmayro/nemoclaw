#!/bin/bash
# ttyd listens on a UNIX socket that only root in this container can open;
# auth-proxy.py owns the public port and checks the login, so no credential
# ever appears on a command line (where `ps` on the host would show it).
# -W: writable terminal (ttyd >= 1.7 starts read-only without it).
# -d 3: errors and warnings only.
# nemoclaw-terminal runs the guided first run when nothing is onboarded yet,
# then a login shell.
SOCKET=/run/ttyd/ttyd.sock
mkdir -p "$(dirname "$SOCKET")"
chmod 700 "$(dirname "$SOCKET")"
rm -f "$SOCKET"
exec /usr/bin/ttyd -i "$SOCKET" -W -d 3 \
  -t titleFixed="NemoClaw" \
  /usr/local/bin/nemoclaw-terminal
