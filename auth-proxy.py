#!/usr/bin/env python3
"""Login in front of the web terminal.

ttyd only takes a login on its command line (`-c user:pass`), where any local
user of the Docker host can read it with `ps`. Instead, ttyd listens on a UNIX
socket only root in this container can open, and this proxy owns the public
port: it checks HTTP Basic auth against the credential file, then pipes the
connection (plain HTTP or the terminal's WebSocket) to ttyd.

Every request is checked: a request that is not a WebSocket upgrade is sent
with `Connection: close`, so a keep-alive connection (from a reverse proxy
that pools connections, for instance) never carries an unchecked request.

Environment: TTYD_PORT (default 7681), TTYD_AUTH=none (no login),
TTYD_SOCKET (default /run/ttyd/ttyd.sock), TTYD_CREDENTIAL_FILE (default
/run/ttyd-credential, "user:pass", written by the entrypoint).
"""

import asyncio
import base64
import hmac
import os
import sys

PORT = int(os.environ.get("TTYD_PORT", "7681"))
SOCKET = os.environ.get("TTYD_SOCKET", "/run/ttyd/ttyd.sock")
CREDENTIAL_FILE = os.environ.get("TTYD_CREDENTIAL_FILE", "/run/ttyd-credential")
AUTH_OFF = os.environ.get("TTYD_AUTH", "") == "none"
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
BAD_GATEWAY = (
    b"HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/plain\r\nContent-Length: 34\r\n"
    b"Connection: close\r\n\r\nThe web terminal is starting up.\r\n"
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


async def handle(client_reader, client_writer):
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
        try:
            up_reader, up_writer = await asyncio.open_unix_connection(SOCKET)
        except OSError:
            client_writer.write(BAD_GATEWAY)
            await client_writer.drain()
            return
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
    server = await asyncio.start_server(handle, host=None, port=PORT, limit=MAX_HEADER)
    mode = "no login (TTYD_AUTH=none)" if EXPECTED is None else "login required"
    print(f"Web terminal on port {PORT}: {mode}", flush=True)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
