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

Agent dashboards (OpenClaw, Hermes): NemoClaw forwards each sandbox's
dashboard to the host's loopback only (127.0.0.1:<dashboardPort>, 18789 for
the first), and the dashboard accepts only loopback origins unless told
otherwise at onboarding. This proxy serves each one on DASHBOARD_PORT +
(dashboardPort - 18789), 7682 for the first, behind the same login. It
presents each request as a local one (Host and Origin rewritten to the
loopback address), after checking that the browser's Origin, when sent, is
this proxy's own address: another site cannot drive the dashboard with the
login a browser has cached. The dashboard's own token is still required.
It must not listen on the dashboard port itself: NemoClaw refuses to restore
its forward while anything else holds that port. The registry is re-read
every few seconds as sandboxes come and go.

Environment: TTYD_PORT (default 7681), TTYD_AUTH=none (no login),
TTYD_SOCKET (default /run/ttyd/ttyd.sock), TTYD_CREDENTIAL_FILE (default
/run/ttyd-credential, "user:pass", written by the entrypoint),
DASHBOARD_PORT (default TTYD_PORT + 1), NEMOCLAW_DASHBOARDS=off (serve none).
"""

import asyncio
import base64
import hmac
import json
import os
import sys
from urllib.parse import urlsplit

PORT = int(os.environ.get("TTYD_PORT", "7681"))
SOCKET = os.environ.get("TTYD_SOCKET", "/run/ttyd/ttyd.sock")
CREDENTIAL_FILE = os.environ.get("TTYD_CREDENTIAL_FILE", "/run/ttyd-credential")
AUTH_OFF = os.environ.get("TTYD_AUTH", "") == "none"
DASHBOARDS_OFF = os.environ.get("NEMOCLAW_DASHBOARDS", "") == "off"
DASHBOARD_PORT = int(os.environ.get("DASHBOARD_PORT", "") or PORT + 1)
FIRST_DASHBOARD = 18789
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


def dashboard_opener(port):
    async def open_dashboard():
        try:
            return await asyncio.open_connection("127.0.0.1", port), None
        except OSError:
            return None, (
                "The agent dashboard does not answer. In the web terminal: "
                "nemoclaw <name> status, then nemoclaw <name> recover."
            )

    return open_dashboard


def wanted_dashboards():
    """{public port: dashboard port} for every sandbox with a dashboard."""
    try:
        with open(SANDBOXES) as f:
            sandboxes = json.load(f).get("sandboxes") or {}
    except (OSError, ValueError, AttributeError):
        return {}
    wanted = {}
    for entry in sandboxes.values():
        port = (entry or {}).get("dashboardPort")
        if isinstance(port, int) and FIRST_DASHBOARD <= port < FIRST_DASHBOARD + 100:
            wanted[DASHBOARD_PORT + port - FIRST_DASHBOARD] = port
    return wanted


async def serve_dashboards():
    servers = {}
    while True:
        wanted = wanted_dashboards()
        for public in list(servers):
            if wanted.get(public) != servers[public][1]:
                servers.pop(public)[0].close()
        for public, port in wanted.items():
            if public in servers:
                continue
            opener = dashboard_opener(port)
            try:
                server = await asyncio.start_server(
                    lambda r, w, o=opener, p=port: handle(r, w, o, p),
                    host=None,
                    port=public,
                    limit=MAX_HEADER,
                )
            except OSError as error:
                print(f"Agent dashboard: port {public} unavailable ({error}), retrying", flush=True)
                continue
            servers[public] = (server, port)
            print(f"Agent dashboard on port {public}: {MODE}", flush=True)
        await asyncio.sleep(5)


def load_expected():
    if AUTH_OFF:
        return None
    with open(CREDENTIAL_FILE, "rb") as f:
        credential = f.read().strip()
    if b":" not in credential:
        sys.exit(f"auth-proxy: {CREDENTIAL_FILE} must hold user:password")
    return b"Basic " + base64.b64encode(credential)


EXPECTED = load_expected()
MODE = "no login (TTYD_AUTH=none)" if EXPECTED is None else "login required"


def authorized(headers):
    if EXPECTED is None:
        return True
    for name, value in headers:
        if name == b"authorization":
            return hmac.compare_digest(value, EXPECTED)
    return False


FORBIDDEN = (
    b"HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\nContent-Length: 29\r\n"
    b"Connection: close\r\n\r\nCross-origin request refused\n"
)


def same_origin(headers):
    """True when the request sends no Origin, or the Origin is this server."""
    values = dict(headers)
    origin, host = values.get(b"origin"), values.get(b"host")
    if origin is None:
        return True
    return host is not None and urlsplit(origin.decode("latin-1")).netloc.encode("latin-1") == host


def rewrite(head, local_port=None):
    """Parse the request head; return (headers, new head bytes) or None.

    local_port: present the request to a loopback dashboard on that port.
    """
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
        if local_port and name == b"host":
            line = b"Host: 127.0.0.1:%d" % local_port
        elif local_port and name == b"origin":
            line = b"Origin: http://127.0.0.1:%d" % local_port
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


async def handle(client_reader, client_writer, open_upstream, local_port=None):
    try:
        try:
            head = await asyncio.wait_for(
                client_reader.readuntil(b"\r\n\r\n"), HEADER_TIMEOUT
            )
        except (asyncio.IncompleteReadError, asyncio.LimitOverrunError, asyncio.TimeoutError):
            return
        parsed = rewrite(head[:-4], local_port)
        if parsed is None:
            client_writer.write(BAD_REQUEST)
            await client_writer.drain()
            return
        headers, new_head = parsed
        if not authorized(headers):
            client_writer.write(UNAUTHORIZED)
            await client_writer.drain()
            return
        if local_port and not same_origin(headers):
            client_writer.write(FORBIDDEN)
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
    server = await asyncio.start_server(
        lambda r, w: handle(r, w, open_terminal), host=None, port=PORT, limit=MAX_HEADER
    )
    print(f"Web terminal on port {PORT}: {MODE}", flush=True)
    tasks = [server.serve_forever()]
    if not DASHBOARDS_OFF:
        tasks.append(serve_dashboards())
    await asyncio.gather(*tasks)


if __name__ == "__main__":
    asyncio.run(main())
