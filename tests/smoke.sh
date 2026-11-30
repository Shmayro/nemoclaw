#!/bin/bash
# Smoke test for a built image, run by CI before anything is pushed.
#
#   tests/smoke.sh IMAGE [EXPECTED_NEMOCLAW_VERSION]
#
# Checks: the CLIs answer (nemoclaw, openshell), the container starts and
# stays healthy, the web terminal answers and asks for a login by default
# (generated password printed once, persisted, reused on restart), a
# TTYD_USER/TTYD_PASS pair replaces it, and `nemoclaw onboard` passes its
# preflight checks against the host Docker. Onboarding is stopped once
# preflight passes: no API key is needed and no sandbox is created.
#
# Needs: docker with the socket at /var/run/docker.sock, curl, a free port
# 7681 and 8080 on the host (it uses host networking, like users do).
set -euo pipefail

IMAGE="${1:?usage: tests/smoke.sh IMAGE [EXPECTED_NEMOCLAW_VERSION]}"
EXPECTED_VERSION="${2:-}"
NAME="nemoclaw-smoke-$$"
VOLUME="nemoclaw-smoke-$$"
PORT="${SMOKE_TTYD_PORT:-7681}"

pass() { printf '  ok   %s\n' "$*"; }
fail() { printf '  FAIL %s\n' "$*" >&2; docker logs "$NAME" 2>&1 | tail -40 >&2 || true; exit 1; }

openshell_networks() { docker network ls -q --filter label=openshell.ai/managed-by=openshell | sort; }
NETWORKS_BEFORE="$(openshell_networks)"
cleanup() {
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  docker volume rm "$VOLUME" >/dev/null 2>&1 || true
  # The onboarding preflight may create OpenShell's bridge network: remove
  # only the ones this run created.
  comm -13 <(printf '%s\n' "$NETWORKS_BEFORE") <(openshell_networks) \
    | xargs -r docker network rm >/dev/null 2>&1 || true
}
trap cleanup EXIT

http_code() { curl -s -o /dev/null -w '%{http_code}' "$@" "http://127.0.0.1:${PORT}/" || true; }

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
docker run --rm "$IMAGE" openshell --version >/dev/null 2>&1 || fail "openshell --version exited non-zero"
pass "openshell --version: $(docker run --rm "$IMAGE" openshell --version 2>/dev/null)"

# ── 2. Starts, web terminal asks for a generated login ──
start
code="$(http_code)"
[ "$code" = "401" ] || fail "web terminal without credentials answered ${code}, expected 401 (login required by default)"
pass "web terminal requires a login by default"
password="$(docker logs "$NAME" 2>&1 | sed -n 's/^  password: //p' | head -1)"
[ -n "$password" ] || fail "no generated password printed in the logs"
code="$(http_code -u "nemoclaw:${password}")"
[ "$code" = "200" ] || fail "generated login answered ${code}, expected 200"
pass "generated password printed once and accepted"
docker exec "$NAME" pgrep -af ttyd | grep -q -- ' -W' || fail "ttyd runs read-only (no -W)"
pass "web terminal is writable"

# ── 3. Password persists across a restart and is not printed again ──
docker restart "$NAME" >/dev/null
for _ in $(seq 1 30); do [ "$(http_code)" != "000" ] && break; sleep 1; done
code="$(http_code -u "nemoclaw:${password}")"
[ "$code" = "200" ] || fail "after restart the generated login answered ${code}, expected 200"
[ "$(docker logs "$NAME" 2>&1 | grep -c '^  password: ')" = "1" ] || fail "password printed more than once"
docker logs "$NAME" 2>&1 | grep -q 'credential:' && fail "ttyd prints the credential in the logs"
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
docker rm -f "$NAME" >/dev/null

# ── 6. TTYD_USER/TTYD_PASS replace the generated login ──
docker volume rm "$VOLUME" >/dev/null
start -e TTYD_USER=alice -e TTYD_PASS=s3cret-smoke
[ "$(http_code -u alice:s3cret-smoke)" = "200" ] || fail "TTYD_USER/TTYD_PASS login refused"
docker logs "$NAME" 2>&1 | grep -q '^  password: ' && fail "a password was generated although TTYD_USER/TTYD_PASS were set"
pass "TTYD_USER/TTYD_PASS used instead of a generated password"

echo "Smoke test passed: ${IMAGE} (NemoClaw ${version})"
