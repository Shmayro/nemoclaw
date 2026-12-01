#!/usr/bin/env python3
"""Login in front of the web terminal and the agent's dashboard.

ttyd only takes a login on its command line (`-c user:pass`), where any local
user of the Docker host can read it with `ps`. Instead, ttyd listens on a UNIX
socket only root in this container can open, and this proxy owns the public
port: it checks HTTP Basic auth against the credential file, then pipes the
connection (plain HTTP or the terminal's WebSocket) to ttyd.

Every request is checked: a request that is not a WebSocket upgrade is sent
with `Connection: close`, so a keep-alive connection (from a reverse proxy
that pools connections, for instance) never carries an unchecked request.

The agent dashboard (OpenClaw, Hermes) is forwarded by NemoClaw to the
host's loopback only. DASHBOARD_PORT (default TTYD_PORT + 1) serves it to the
network behind the same login, forwarding to the default sandbox's dashboard
port, read from NemoClaw's registry for each connection.

Environment: TTYD_PORT (default 7681), TTYD_AUTH=none (no login),
TTYD_SOCKET (default /run/ttyd/ttyd.sock), TTYD_CREDENTIAL_FILE (default
/run/ttyd-credential, "user:pass", written by the entrypoint),
DASHBOARD_PORT (default TTYD_PORT + 1, "off" to disable).
"""

import asyncio
import base64
import hmac
import json
import os
import sys

PORT = int(os.environ.get("TTYD_PORT", "7681"))
SOCKET = os.environ.get("TTYD_SOCKET", "/run/ttyd/ttyd.sock")
CREDENTIAL_FILE = os.environ.get("TTYD_CREDENTIAL_FILE", "/run/ttyd-credential")
AUTH_OFF = os.environ.get("TTYD_AUTH", "") == "none"
DASHBOARD_PORT = os.environ.get("DASHBOARD_PORT", "") or str(PORT + 1)
SANDBOXES = os.path.join(os.environ.get("HOME", "/nemoclaw-data/home"), ".nemoclaw", "sandboxes.json")
MAX_HEADER = 32 * 1024
HEADER_TIMEOUT = 30

UNAUTHORIZED = (
    b"HTTP/1.1 401 Unauthorized\r\n"
    b'WWW-Authenticate: Basic realm="NemoClaw web terminal", charset="UTF-8"\r\n'
    b"Content-Type: text/plain\r\n"
    b"Content-Length: 13\r\n"
    b"Connection: close\r\n\r\n"
    b"Unauthorized\n"
)
BAD_REQUEST = b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"


def bad_gateway(text):
    body = text.encode() + b"\n"
    return (
        b"HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/plain; charset=utf-8\r\n"
        b"Content-Length: " + str(len(body)).encode() + b"\r\nConnection: close\r\n\r\n" + body
    )


async def open_terminal():
    try:
        return await asyncio.open_unix_connection(SOCKET), None
    except OSError:
        return None, "The web terminal is starting up."


async def open_dashboard():
    """Connect to the default sandbox's dashboard forward on loopback."""
    try:
        with open(SANDBOXES) as f:
            registry = json.load(f)
        sandboxes = registry.get("sandboxes") or {}
        name = registry.get("defaultSandbox") or next(iter(sandboxes), None)
        port = (sandboxes.get(name) or {}).get("dashboardPort")
    except (OSError, ValueError, AttributeError):
        port = None
    if not port:
        return None, "No agent dashboard yet: finish the first run in the web terminal."
    try:
        return await asyncio.open_connection("127.0.0.1", int(port)), None
    except OSError:
        return None, (
            "The agent dashboard does not answer. In the web terminal: "
            "nemoclaw <name> status, then nemoclaw <name> recover."
        )


def load_expected():
    if AUTH_OFF:
        return None
    with open(CREDENTIAL_FILE, "rb") as f:
        credential = f.read().strip()
    if b":" not in credential:
        sys.exit(f"auth-proxy: {CREDENTIAL_FILE} must hold user:password")
    return b"Basic " + base64.b64encode(credential)


EXPECTED = load_expected()


def authorized(headers):
    if EXPECTED is None:
        return True
    for name, value in headers:
        if name == b"authorization":
            return hmac.compare_digest(value, EXPECTED)
    return False


def rewrite(head):
    """Parse the request head; return (headers, new head bytes) or None."""
    lines = head.split(b"\r\n")
    request_line, raw_headers = lines[0], lines[1:]
    if len(request_line.split(b" ")) != 3:
        return None
    headers = []
    for line in raw_headers:
        if not line:
            continue
        name, sep, value = line.partition(b":")
        if not sep:
            return None
        headers.append((name.strip().lower(), value.strip()))
    upgrade = any(
        n == b"upgrade" and v.lower() == b"websocket" for n, v in headers
    )
    out = [request_line]
    for line in raw_headers:
        name = line.partition(b":")[0].strip().lower()
        if not line or name == b"authorization":
            continue
        if not upgrade and name in (b"connection", b"keep-alive", b"proxy-connection"):
            continue
        out.append(line)
    if not upgrade:
        out.append(b"Connection: close")
    return headers, b"\r\n".join(out) + b"\r\n\r\n"


async def pipe(reader, writer):
    try:
        while True:
            data = await reader.read(65536)
            if not data:
                break
            writer.write(data)
            await writer.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass


async def handle(client_reader, client_writer, open_upstream):
    try:
        try:
            head = await asyncio.wait_for(
                client_reader.readuntil(b"\r\n\r\n"), HEADER_TIMEOUT
            )
        except (asyncio.IncompleteReadError, asyncio.LimitOverrunError, asyncio.TimeoutError):
            return
        parsed = rewrite(head[:-4])
        if parsed is None:
            client_writer.write(BAD_REQUEST)
            await client_writer.drain()
            return
        headers, new_head = parsed
        if not authorized(headers):
            client_writer.write(UNAUTHORIZED)
            await client_writer.drain()
            return
        upstream, error = await open_upstream()
        if upstream is None:
            client_writer.write(bad_gateway(error))
            await client_writer.drain()
            return
        up_reader, up_writer = upstream
        up_writer.write(new_head)
        await up_writer.drain()
        # Either side closing ends the exchange: ttyd closes after a plain
        # request (Connection: close), either side ends a WebSocket.
        tasks = [
            asyncio.ensure_future(pipe(client_reader, up_writer)),
            asyncio.ensure_future(pipe(up_reader, client_writer)),
        ]
        _, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        for task in pending:
            task.cancel()
        await asyncio.gather(*pending, return_exceptions=True)
        up_writer.close()
    except ConnectionError:
        pass
    finally:
        try:
            client_writer.close()
        except Exception:
            pass


async def main():
    servers = [
        await asyncio.start_server(
            lambda r, w: handle(r, w, open_terminal), host=None, port=PORT, limit=MAX_HEADER
        )
    ]
    mode = "no login (TTYD_AUTH=none)" if EXPECTED is None else "login required"
    print(f"Web terminal on port {PORT}: {mode}", flush=True)
    if DASHBOARD_PORT != "off":
        servers.append(
            await asyncio.start_server(
                lambda r, w: handle(r, w, open_dashboard),
                host=None,
                port=int(DASHBOARD_PORT),
                limit=MAX_HEADER,
            )
        )
        print(f"Agent dashboard on port {DASHBOARD_PORT}: {mode}", flush=True)
    await asyncio.gather(*(server.serve_forever() for server in servers))


if __name__ == "__main__":
    asyncio.run(main())
