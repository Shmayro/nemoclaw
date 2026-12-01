#!/bin/bash
# Smoke test for a built image, run by CI before anything is pushed.
#
#   tests/smoke.sh IMAGE [EXPECTED_NEMOCLAW_VERSION]
#
# Checks: the CLIs answer (nemoclaw, openshell) without Node warnings, the
# container starts and stays healthy, the web terminal answers through the
# login proxy (a login page and a session cookie, never the browser's popup)
# and asks for a login by default (generated password printed
# once, persisted, reused on restart, never on a command line), its WebSocket
# works through the proxy, the first terminal session opens the guided first
# run, a TTYD_USER/TTYD_PASS pair replaces the login and TTYD_AUTH=none turns
# it off, `nemoclaw onboard` passes its preflight checks against the host
# Docker, the OpenShell gateway comes back after a container restart, and the
# zero-question first run refuses a data mount sandboxes cannot use, and
# NEMOCLAW_DATA moves the data directory (HOME and the sandbox binary follow).
# Onboarding is stopped once preflight passes: no API key is needed and no
# sandbox is created.
#
# Needs: docker with the socket at /var/run/docker.sock, curl, a free port
# 7681 and 8080 on the host (it uses host networking, like users do).
set -euo pipefail

IMAGE="${1:?usage: tests/smoke.sh IMAGE [EXPECTED_NEMOCLAW_VERSION]}"
HERE="$(cd "$(dirname "$0")" && pwd)"
EXPECTED_VERSION="${2:-}"
NAME="nemoclaw-smoke-$$"
VOLUME="nemoclaw-smoke-$$"
PORT="${SMOKE_TTYD_PORT:-7681}"

pass() { printf '  ok   %s\n' "$*"; }
fail() { printf '  FAIL %s\n' "$*" >&2; docker logs "$NAME" 2>&1 | tail -40 >&2 || true; exit 1; }

openshell_networks() { docker network ls -q --filter label=openshell.ai/managed-by=openshell | sort; }
NETWORKS_BEFORE="$(openshell_networks)"
SAME_PATH=""
cleanup() {
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  docker volume rm "$VOLUME" >/dev/null 2>&1 || true
  if [ -n "$SAME_PATH" ]; then
    docker run --rm -v /nemoclaw-data:/d --entrypoint find "$IMAGE" /d -mindepth 1 -delete >/dev/null 2>&1 || true
  fi
  # The onboarding preflight may create OpenShell's bridge network: remove
  # only the ones this run created.
  comm -13 <(printf '%s\n' "$NETWORKS_BEFORE") <(openshell_networks) \
    | xargs -r docker network rm >/dev/null 2>&1 || true
}
trap cleanup EXIT

http_code() { curl -s -o /dev/null -w '%{http_code}' "$@" "http://127.0.0.1:${PORT}/" || true; }
ws_code() {
  curl -s -m 3 -o /dev/null -w '%{http_code}' "$@" \
    -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
    -H 'Sec-WebSocket-Key: c21va2UtdGVzdC1ub25jZQ==' -H 'Sec-WebSocket-Protocol: tty' \
    "http://127.0.0.1:${PORT}/ws" || true
}
# grep -q would stop reading early and, with pipefail, fail the pipeline.
logs_have() { docker logs "$NAME" 2>&1 | grep -c -- "$1" >/dev/null; }
# Drive the web terminal's program in a pseudo-terminal inside the container.
drive() { docker exec "$NAME" python3 /tmp/pty-drive.py "$@"; }

start() {
  docker run -d --name "$NAME" --network host \
    -e TTYD_PORT="$PORT" \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v "$VOLUME":/nemoclaw-data "$@" "$IMAGE" >/dev/null
  for _ in $(seq 1 30); do
    [ "$(http_code)" != "000" ] && return 0
    sleep 1
  done
  fail "web terminal did not answer on port ${PORT} within 30s"
}

echo "Smoke test: ${IMAGE}"

# ── 1. CLIs ──
version_out="$(docker run --rm "$IMAGE" nemoclaw --version 2>/dev/null)" || fail "nemoclaw --version exited non-zero"
version="$(printf '%s\n' "$version_out" | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+[^ ]*' | head -1)"
[ -n "$version" ] || fail "nemoclaw --version printed no version: ${version_out}"
if [ -n "$EXPECTED_VERSION" ] && [ "$version" != "$EXPECTED_VERSION" ]; then
  fail "nemoclaw is ${version}, expected ${EXPECTED_VERSION}"
fi
pass "nemoclaw --version: ${version}"
docker run --rm "$IMAGE" nemoclaw --version 2>&1 | grep -q ExperimentalWarning \
  && fail "nemoclaw prints Node warnings (NODE_NO_WARNINGS unset)"
pass "no Node warnings"
docker run --rm "$IMAGE" openshell --version >/dev/null 2>&1 || fail "openshell --version exited non-zero"
pass "openshell --version: $(docker run --rm "$IMAGE" openshell --version 2>/dev/null)"

# ── 2. Starts, web terminal asks for a generated login ──
start
code="$(http_code)"
[ "$code" = "401" ] || fail "web terminal without credentials answered ${code}, expected 401 (login required by default)"
pass "web terminal requires a login by default"
password="$(docker logs "$NAME" 2>&1 | awk '/^  password: / && !seen { print substr($0, 13); seen = 1 }')"
[ -n "$password" ] || fail "no generated password printed in the logs"
code="$(http_code -u "nemoclaw:${password}")"
[ "$code" = "200" ] || fail "generated login answered ${code}, expected 200"
pass "generated password printed once and accepted"
[ "$(curl -s -o /dev/null -D - "http://127.0.0.1:${PORT}/" | grep -ci '^www-authenticate' || true)" = 0 ] \
  || fail "the browser's login popup is requested (WWW-Authenticate)"
[ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Accept: text/html' "http://127.0.0.1:${PORT}/")" = "303" ] \
  || fail "a browser without a session is not sent to the login page"
login() { # login PASSWORD -> prints the HTTP status, keeps the cookie in $JAR
  curl -s -o /dev/null -w '%{http_code}' -c "$JAR" -H "Origin: http://127.0.0.1:${PORT}" \
    --data-urlencode "password=$1" -d next=/ -d remember=1 "http://127.0.0.1:${PORT}/__nemoclaw/login"
}
JAR="$(mktemp)"
[ "$(login wrong-password)" = "200" ] || fail "a wrong password did not show the login page again"
grep -q nemoclaw_session "$JAR" && fail "a wrong password got a session"
[ "$(login "$password")" = "303" ] || fail "the login page refused the generated password"
[ "$(http_code -b "$JAR")" = "200" ] || fail "the session cookie does not open the terminal"
[ "$(ws_code -b "$JAR" -H "Origin: http://127.0.0.1:${PORT}")" = "101" ] || fail "the session cookie does not open the terminal WebSocket"
[ "$(ws_code -b "$JAR" -H 'Origin: https://evil.example')" = "403" ] || fail "a cross-site WebSocket was not refused"
rm -f "$JAR"
pass "login page: no browser popup, session cookie opens the terminal, cross-site refused"
docker exec "$NAME" pgrep -af ttyd | grep -q -- ' -W' || fail "ttyd runs read-only (no -W)"
pass "web terminal is writable"
[ "$(ws_code)" = "401" ] || fail "terminal WebSocket without credentials was not refused"
[ "$(ws_code -u "nemoclaw:${password}")" = "101" ] || fail "terminal WebSocket through the login proxy did not open"
pass "terminal WebSocket goes through the login proxy"
docker exec "$NAME" ps -eww -o args | grep -cF -- "$password" >/dev/null && fail "the password is on a process command line (ps shows it)"
pass "the password is on no command line"

# ── 3. Password persists across a restart and is not printed again ──
docker restart "$NAME" >/dev/null
for _ in $(seq 1 30); do [ "$(http_code)" != "000" ] && break; sleep 1; done
code="$(http_code -u "nemoclaw:${password}")"
[ "$code" = "200" ] || fail "after restart the generated login answered ${code}, expected 200"
[ "$(docker logs "$NAME" 2>&1 | grep -c '^  password: ')" = "1" ] || fail "password printed more than once"
logs_have 'credential:' && fail "ttyd prints the credential in the logs"
pass "password persisted in the volume, printed only once"

# ── 4. Health check goes healthy ──
for _ in $(seq 1 24); do
  health="$(docker inspect -f '{{.State.Health.Status}}' "$NAME")"
  [ "$health" = "healthy" ] && break
  sleep 5
done
[ "$health" = "healthy" ] || fail "container health is ${health}"
pass "container healthy"

# ── 5. Onboarding preflight against the host Docker ──
preflight="$(docker exec "$NAME" bash -lc \
  'timeout 300 nemoclaw onboard --non-interactive --yes-i-accept-third-party-software 2>&1 \
     | sed -n "/\[1\/8\]/,/\[2\/8\]/p" | sed "/\[2\/8\]/q"' || true)"
printf '%s\n' "$preflight" | sed 's/^/       /'
printf '%s\n' "$preflight" | grep -q '\[2/8\]' || fail "onboarding preflight did not complete"
if printf '%s\n' "$preflight" | grep -q '✗'; then fail "onboarding preflight reported a failed check"; fi
pass "onboarding preflight passed"

# ── 6. A named volume: warned in the logs and in the terminal ──
logs_have 'is not mounted from the same path on the host' \
  || fail "no warning in the logs for a named-volume data mount"
docker cp "${HERE}/pty-drive.py" "$NAME:/tmp/pty-drive.py" >/dev/null
drive 30 'Sandboxes cannot start with this container.s data mount=>exit\n' -- nemoclaw-terminal >/dev/null \
  || fail "the terminal does not explain that sandboxes need a same-path data mount"
pass "named-volume data mount explained in the logs and the terminal"

# ── 7. The OpenShell gateway comes back after a container restart ──
if docker exec "$NAME" test -s /nemoclaw-data/home/.local/state/nemoclaw/openshell-docker-gateway/runtime.json; then
  docker restart "$NAME" >/dev/null
  for _ in $(seq 1 60); do
    logs_have 'OpenShell gateway started' && break
    sleep 2
  done
  docker exec "$NAME" pgrep -f openshell-gateway >/dev/null 2>&1 \
    || fail "the OpenShell gateway did not start again after a container restart"
  logs_have 'OpenShell gateway started' || fail "gateway restart not reported"
  pass "OpenShell gateway started again after a restart"
else
  pass "no gateway left by the preflight, restart check skipped"
fi
docker rm -f "$NAME" >/dev/null

# ── 8. TTYD_USER/TTYD_PASS replace the generated login ──
docker volume rm "$VOLUME" >/dev/null
start -e TTYD_USER=alice -e TTYD_PASS=s3cret-smoke
[ "$(http_code -u alice:s3cret-smoke)" = "200" ] || fail "TTYD_USER/TTYD_PASS login refused"
logs_have '^  password: ' && fail "a password was generated although TTYD_USER/TTYD_PASS were set"
pass "TTYD_USER/TTYD_PASS used instead of a generated password"
docker exec "$NAME" ps -eww -o args | grep -cF -- 's3cret-smoke' >/dev/null && fail "TTYD_PASS is on a process command line"
docker rm -f "$NAME" >/dev/null

# ── 9. TTYD_AUTH=none turns the login off ──
docker volume rm "$VOLUME" >/dev/null
start -e TTYD_AUTH=none
[ "$(http_code)" = "200" ] || fail "TTYD_AUTH=none still asks for a login"
pass "TTYD_AUTH=none turns the login off"
docker rm -f "$NAME" >/dev/null

# ── 10. Zero-question first run refuses a data mount sandboxes cannot use ──
docker volume rm "$VOLUME" >/dev/null
start -e NEMOCLAW_AGENT=openclaw -e NVIDIA_API_KEY=nvapi-smoke-not-a-key
for _ in $(seq 1 30); do
  logs_have 'First run: onboarding skipped' && break
  sleep 1
done
logs_have 'First run: onboarding skipped' \
  || fail "zero-question first run did not refuse a named-volume data mount"
logs_have 'nvapi-smoke-not-a-key' && fail "the API key was printed in the logs"
pass "zero-question first run checks the data mount first, key not logged"
docker rm -f "$NAME" >/dev/null

# ── 11. Same-path data mount: the first terminal session opens the guided first run ──
# Needs /nemoclaw-data on the host, so it runs only where it does not exist yet
# (CI runners); its content is removed afterwards.
# SMOKE_SAME_PATH=1 also allows an existing but empty /nemoclaw-data; a
# non-empty one may be a real install and is never touched.
if [ -e /nemoclaw-data ] && { [ "${SMOKE_SAME_PATH:-}" != 1 ] \
  || [ -n "$(docker run --rm -v /nemoclaw-data:/d --entrypoint ls "$IMAGE" -A /d)" ]; }; then
  pass "same-path checks skipped: /nemoclaw-data exists on this host (SMOKE_SAME_PATH=1 runs them when it is empty)"
else
  SAME_PATH=1
  docker run -d --name "$NAME" --network host -e TTYD_PORT="$PORT" \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v /nemoclaw-data:/nemoclaw-data "$IMAGE" >/dev/null
  for _ in $(seq 1 30); do [ "$(http_code)" != "000" ] && break; sleep 1; done
  [ "$(docker exec "$NAME" nemoclaw-firstrun check-mount)" = ok ] || fail "same-path data mount not recognised"
  logs_have 'is not mounted from the same path' && fail "same-path data mount warned about"
  docker exec "$NAME" test -x /nemoclaw-data/bin/openshell-sandbox || fail "sandbox supervisor binary not in the data directory"
  docker cp "${HERE}/pty-drive.py" "$NAME:/tmp/pty-drive.py" >/dev/null
  drive 30 'Choose \[1\]: =>2\n' 'Choose \[1\]: =>\x03' 'Skipped=>exit\n' -- nemoclaw-terminal >/dev/null \
    || fail "the first terminal session did not open the guided first run"
  [ "$(docker exec "$NAME" nemoclaw-firstrun status)" = skipped ] || fail "skipping the first run was not recorded"
  drive 30 'not set up yet=>exit\n' -- nemoclaw-terminal >/dev/null \
    || fail "after a skip, the terminal does not remind how to onboard"
  pass "same-path mount: guided first run on the first terminal session, a reminder after a skip"
  docker rm -f "$NAME" >/dev/null
fi

# ── 12. NEMOCLAW_DATA moves the data directory (Unraid, TrueNAS, Umbrel) ──
# A fresh host directory under /tmp, mounted at the same path; removed afterwards.
CUSTOM_PARENT="${SMOKE_CUSTOM_PARENT:-/tmp}"
CUSTOM="${CUSTOM_PARENT}/nemoclaw-smoke-data-$$"
remove_custom() {
  docker run --rm -v "${CUSTOM_PARENT}:/p" --entrypoint rm "$IMAGE" -rf "/p/$(basename "$CUSTOM")" >/dev/null 2>&1 || true
}
trap 'cleanup; remove_custom' EXIT
docker run -d --name "$NAME" --network host -e TTYD_PORT="$PORT" \
  -e NEMOCLAW_DATA="$CUSTOM" \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v "$CUSTOM:$CUSTOM" "$IMAGE" >/dev/null
for _ in $(seq 1 30); do [ "$(http_code)" != "000" ] && break; sleep 1; done
[ "$(http_code)" = "401" ] || fail "web terminal with NEMOCLAW_DATA did not ask for a login"
[ "$(docker exec "$NAME" nemoclaw-firstrun check-mount)" = ok ] || fail "NEMOCLAW_DATA same-path mount not recognised"
logs_have 'is not mounted from the same path' && fail "NEMOCLAW_DATA same-path mount warned about"
docker exec "$NAME" test -s "$CUSTOM/.ttyd-credentials" || fail "login password not kept in NEMOCLAW_DATA"
docker exec "$NAME" test -x "$CUSTOM/bin/openshell-sandbox" || fail "sandbox supervisor binary not in NEMOCLAW_DATA"
for shell in 'bash -c' 'bash -lc' 'bash -ic'; do
  got="$(docker exec "$NAME" $shell 'echo "$HOME $NEMOCLAW_OPENSHELL_SANDBOX_BIN"' 2>/dev/null | tail -1)"
  [ "$got" = "$CUSTOM/home $CUSTOM/bin/openshell-sandbox" ] \
    || fail "docker exec ${shell}: HOME and sandbox binary are '${got}', expected under ${CUSTOM}"
done
# Direct execs (no shell) must use the moved HOME as well.
docker exec "$NAME" nemoclaw list >/dev/null 2>&1 || true
docker exec "$NAME" openshell sandbox list >/dev/null 2>&1 || true
[ "$(docker exec "$NAME" bash -c 'command -v openshell')" = /root/.local/bin/openshell ] \
  || fail "openshell is not reached through its wrapper"
[ -z "$(docker exec "$NAME" find /nemoclaw-data -mindepth 1 -print -quit)" ] \
  || fail "something was written to /nemoclaw-data although NEMOCLAW_DATA moved it"
[ "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/nemoclaw-data"}}x{{end}}{{end}}' "$NAME")" = "" ] \
  || fail "an anonymous volume is still created at /nemoclaw-data"
curl -s -H 'Accept: text/html' "http://127.0.0.1:${PORT}/__nemoclaw/login" | grep -qF "$CUSTOM/.ttyd-credentials" \
  || fail "the login page does not point at the password in NEMOCLAW_DATA"
docker cp "${HERE}/pty-drive.py" "$NAME:/tmp/pty-drive.py" >/dev/null
drive 30 'Choose \[1\]: =>2\n' 'Choose \[1\]: =>\x03' 'Skipped=>exit\n' -- nemoclaw-terminal >/dev/null \
  || fail "with NEMOCLAW_DATA, the first terminal session did not open the guided first run"
docker exec "$NAME" test -d "$CUSTOM/home/.nemoclaw-image" || fail "first-run state not kept under NEMOCLAW_DATA"
pass "NEMOCLAW_DATA: same-path mount recognised, login, HOME and sandbox binary under it in every shell"

echo "Smoke test passed: ${IMAGE} (NemoClaw ${version})"
