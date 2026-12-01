#!/usr/bin/env python3
"""Login in front of the web terminal and the agents' dashboards.

ttyd only takes a login on its command line (`-c user:pass`), where any local
user of the Docker host can read it with `ps`. Instead, ttyd listens on a UNIX
socket only root in this container can open, and this proxy owns the public
ports and does the login.

Login: a page (/__nemoclaw/login) asks for the password and sets a session
cookie. Cookies are scoped to the host, not the port, so one login covers the
terminal and every dashboard. The cookie is signed with a key derived from the
credential: changing the password logs every browser out, and sessions survive
a container restart. No request ever gets a `WWW-Authenticate` challenge, so
the browser never shows its own login popup (which a web app's background
requests would trigger again and again). An `Authorization: Basic` header with
the same credential is still accepted, for scripts.

Every request is checked: a request that is not a WebSocket upgrade is sent
with `Connection: close`, so a keep-alive connection (from a reverse proxy
that pools connections, for instance) never carries an unchecked request. A
request whose Origin is not this server is refused, so another site cannot
use a logged-in browser (WebSockets included).

Agent dashboards (OpenClaw, Hermes): NemoClaw forwards each sandbox's
dashboard to the host's loopback only (127.0.0.1:<dashboardPort>, 18789 for
the first), and the dashboard accepts only loopback origins unless told
otherwise at onboarding. This proxy serves each one on DASHBOARD_PORT +
(dashboardPort - 18789), 7682 for the first, and presents each request as a
local one (Host and Origin rewritten to the loopback address). The dashboard's
own token is still required. It must not listen on the dashboard port itself:
NemoClaw refuses to restore its forward while anything else holds that port.
The registry is re-read every few seconds as sandboxes come and go.

Environment: TTYD_PORT (default 7681), TTYD_AUTH=none (no login),
TTYD_SOCKET (default /run/ttyd/ttyd.sock), TTYD_CREDENTIAL_FILE (default
/run/ttyd-credential, "user:pass", written by the entrypoint),
DASHBOARD_PORT (default TTYD_PORT + 1), NEMOCLAW_DASHBOARDS=off (serve none).
"""

import asyncio
import base64
import hashlib
import hmac
import html
import json
import os
import sys
import time
from urllib.parse import parse_qs, quote, urlsplit

PORT = int(os.environ.get("TTYD_PORT", "7681"))
SOCKET = os.environ.get("TTYD_SOCKET", "/run/ttyd/ttyd.sock")
CREDENTIAL_FILE = os.environ.get("TTYD_CREDENTIAL_FILE", "/run/ttyd-credential")
AUTH_OFF = os.environ.get("TTYD_AUTH", "") == "none"
DASHBOARDS_OFF = os.environ.get("NEMOCLAW_DASHBOARDS", "") == "off"
DASHBOARD_PORT = int(os.environ.get("DASHBOARD_PORT", "") or PORT + 1)
FIRST_DASHBOARD = 18789
SANDBOXES = os.path.join(os.environ.get("HOME", "/nemoclaw-data/home"), ".nemoclaw", "sandboxes.json")
MAX_HEADER = 32 * 1024
MAX_FORM = 4096
HEADER_TIMEOUT = 30
LOGIN_PATH = "/__nemoclaw/login"
LOGOUT_PATH = "/__nemoclaw/logout"
COOKIE = "nemoclaw_session"
REMEMBER_SECONDS = 30 * 24 * 3600
SESSION_SECONDS = 12 * 3600


def load_credential():
    if AUTH_OFF:
        return None
    with open(CREDENTIAL_FILE, "rb") as f:
        credential = f.read().strip()
    if b":" not in credential:
        sys.exit(f"auth-proxy: {CREDENTIAL_FILE} must hold user:password")
    return credential


CREDENTIAL = load_credential()
MODE = "no login (TTYD_AUTH=none)" if CREDENTIAL is None else "login required"
if CREDENTIAL is not None:
    PASSWORD = CREDENTIAL.split(b":", 1)[1]
    BASIC = b"Basic " + base64.b64encode(CREDENTIAL)
    SIGNING_KEY = hashlib.sha256(b"nemoclaw-session\0" + CREDENTIAL).digest()


# ── Responses ──

def response(status, body=b"", content_type="text/plain; charset=utf-8", extra=()):
    head = [f"HTTP/1.1 {status}".encode()]
    head += [h.encode() for h in extra]
    head += [
        f"Content-Type: {content_type}".encode(),
        f"Content-Length: {len(body)}".encode(),
        b"Cache-Control: no-store",
        b"Connection: close",
    ]
    return b"\r\n".join(head) + b"\r\n\r\n" + body


def redirect(location, extra=()):
    return response("303 See Other", extra=[f"Location: {location}", *extra])


BAD_REQUEST = response("400 Bad Request", b"Bad request\n")
UNAUTHORIZED = response("401 Unauthorized", b"Log in first: open this address in your browser.\n")
FORBIDDEN = response("403 Forbidden", b"Cross-origin request refused\n")


def bad_gateway(text):
    return response("502 Bad Gateway", text.encode() + b"\n")


LOGIN_PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>NemoClaw: log in</title>
<style>
:root {{ --bg: #f4f5f7; --card: #fff; --text: #1d2125; --muted: #5e6670; --line: #d5d9de;
  --accent: #76b900; --accent-text: #fff; --error: #c9372c; }}
@media (prefers-color-scheme: dark) {{ :root {{ --bg: #16181b; --card: #202327; --text: #e6e8eb;
  --muted: #9aa2ab; --line: #3a3f45; --accent: #76b900; --accent-text: #0d0f10; --error: #ff8f80; }} }}
* {{ box-sizing: border-box; }}
body {{ margin: 0; min-height: 100vh; display: grid; place-items: center; padding: 16px;
  background: var(--bg); color: var(--text);
  font: 16px/1.45 system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; }}
main {{ width: 100%; max-width: 360px; background: var(--card); border: 1px solid var(--line);
  border-radius: 12px; padding: 28px 24px; }}
h1 {{ margin: 0 0 4px; font-size: 1.25rem; }}
p {{ margin: 0 0 20px; color: var(--muted); font-size: .9rem; }}
label {{ display: block; font-size: .9rem; margin-bottom: 6px; }}
input[type=password] {{ width: 100%; padding: 10px 12px; font: inherit; color: inherit;
  background: transparent; border: 1px solid var(--line); border-radius: 8px; }}
input[type=password]:focus {{ outline: 2px solid var(--accent); outline-offset: 1px; }}
.remember {{ display: flex; gap: 8px; align-items: center; margin: 14px 0 20px;
  font-size: .9rem; color: var(--muted); }}
button {{ width: 100%; padding: 10px; font: inherit; font-weight: 600; border: 0;
  border-radius: 8px; background: var(--accent); color: var(--accent-text); cursor: pointer; }}
.error {{ color: var(--error); font-size: .9rem; margin: -8px 0 16px; }}
code {{ font-size: .85em; }}
</style></head>
<body><main>
<h1>NemoClaw</h1>
<p>Enter the web-terminal password. It was printed once in <code>docker logs</code>;
see it again with <code>docker exec nemoclaw cat /nemoclaw-data/.ttyd-credentials</code>.</p>
<form method="post" action="{action}">
{error}
<label for="password">Password</label>
<input id="password" name="password" type="password" autocomplete="current-password" autofocus required>
<input type="hidden" name="next" value="{next}">
<input type="hidden" name="hash" id="hash" value="">
<label class="remember"><input type="checkbox" name="remember" value="1" checked> Remember this browser for 30 days</label>
<button type="submit">Log in</button>
</form>
</main>
<script>document.getElementById("hash").value = location.hash;</script>
</body></html>
"""


def login_page(next_path, failed=False):
    error = '<div class="error" role="alert">Wrong password.</div>' if failed else ""
    body = LOGIN_PAGE.format(
        action=LOGIN_PATH, next=html.escape(next_path, quote=True), error=error
    ).encode()
    return response("200 OK", body, "text/html; charset=utf-8")


# ── Sessions ──

def make_session(seconds):
    expiry = str(int(time.time()) + seconds)
    signature = hmac.new(SIGNING_KEY, expiry.encode(), hashlib.sha256).hexdigest()
    return f"{expiry}.{signature}"


def valid_session(value):
    expiry, _, signature = value.partition(".")
    if not expiry.isdigit() or int(expiry) < time.time():
        return False
    expected = hmac.new(SIGNING_KEY, expiry.encode(), hashlib.sha256).hexdigest()
    return hmac.compare_digest(signature, expected)


def cookies(headers):
    jar = {}
    for name, value in headers:
        if name == b"cookie":
            for part in value.decode("latin-1").split(";"):
                key, _, val = part.strip().partition("=")
                jar.setdefault(key, val)
    return jar


def authorized(headers):
    if CREDENTIAL is None:
        return True
    for name, value in headers:
        if name == b"authorization" and hmac.compare_digest(value, BASIC):
            return True
    session = cookies(headers).get(COOKIE)
    return bool(session) and valid_session(session)


def safe_next(path):
    """A same-server path to go back to after login, never another site."""
    if not path.startswith("/") or path.startswith("//") or path.startswith(LOGIN_PATH):
        return "/"
    return path


# ── Requests ──

def parse(head):
    """(method, target, headers, raw header lines) or None."""
    lines = head.split(b"\r\n")
    parts = lines[0].split(b" ")
    if len(parts) != 3:
        return None
    headers = []
    for line in lines[1:]:
        if not line:
            continue
        name, sep, value = line.partition(b":")
        if not sep:
            return None
        headers.append((name.strip().lower(), value.strip()))
    return parts[0].decode("latin-1"), parts[1].decode("latin-1"), headers, lines


def same_origin(headers):
    """True when the request sends no Origin, or the Origin is this server."""
    values = dict(headers)
    origin, host = values.get(b"origin"), values.get(b"host")
    if origin is None:
        return True
    return host is not None and urlsplit(origin.decode("latin-1")).netloc.encode("latin-1") == host


def is_navigation(headers):
    values = dict(headers)
    if values.get(b"sec-fetch-mode") == b"navigate":
        return True
    return b"text/html" in values.get(b"accept", b"")


def upstream_head(lines, headers, local_port=None):
    """The request head sent upstream, without our login and with Connection: close."""
    upgrade = any(n == b"upgrade" and v.lower() == b"websocket" for n, v in headers)
    out = [lines[0]]
    for line in lines[1:]:
        name, _, value = line.partition(b":")
        name = name.strip().lower()
        if not line or name == b"authorization":
            continue
        if not upgrade and name in (b"connection", b"keep-alive", b"proxy-connection"):
            continue
        if name == b"cookie":
            kept = [
                c for c in value.decode("latin-1").split(";")
                if c.strip() and c.strip().partition("=")[0] != COOKIE
            ]
            if not kept:
                continue
            line = ("Cookie:" + ";".join(kept)).encode("latin-1")
        if local_port and name == b"host":
            line = b"Host: 127.0.0.1:%d" % local_port
        elif local_port and name == b"origin":
            line = b"Origin: http://127.0.0.1:%d" % local_port
        out.append(line)
    if not upgrade:
        out.append(b"Connection: close")
    return b"\r\n".join(out) + b"\r\n\r\n"


async def login(method, target, headers, reader):
    query = parse_qs(urlsplit(target).query)
    if method != "POST":
        return login_page(safe_next(query.get("next", ["/"])[0]))
    length = int(dict(headers).get(b"content-length", b"0") or 0)
    if length > MAX_FORM:
        return BAD_REQUEST
    form = parse_qs((await reader.readexactly(length)).decode("utf-8", "replace"))
    next_path = safe_next(form.get("next", ["/"])[0])
    password = form.get("password", [""])[0].encode()
    if not hmac.compare_digest(password, PASSWORD):
        await asyncio.sleep(1)  # slows down guessing
        return login_page(next_path, failed=True)
    remember = form.get("remember", [""])[0] == "1"
    seconds = REMEMBER_SECONDS if remember else SESSION_SECONDS
    cookie = f"{COOKIE}={make_session(seconds)}; Path=/; HttpOnly; SameSite=Lax"
    if remember:
        cookie += f"; Max-Age={REMEMBER_SECONDS}"
    fragment = form.get("hash", [""])[0]
    fragment = fragment if fragment.startswith("#") else ""
    return redirect(next_path + fragment, [f"Set-Cookie: {cookie}"])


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
        parsed = parse(head[:-4])
        if parsed is None:
            client_writer.write(BAD_REQUEST)
            await client_writer.drain()
            return
        method, target, headers, lines = parsed
        path = urlsplit(target).path
        if not same_origin(headers):
            client_writer.write(FORBIDDEN)
        elif CREDENTIAL is not None and path == LOGIN_PATH:
            client_writer.write(await login(method, target, headers, client_reader))
        elif path == LOGOUT_PATH:
            client_writer.write(redirect(LOGIN_PATH, [f"Set-Cookie: {COOKIE}=; Path=/; Max-Age=0"]))
        elif not authorized(headers):
            if method == "GET" and is_navigation(headers):
                client_writer.write(redirect(f"{LOGIN_PATH}?next={quote(target, safe='')}"))
            else:
                client_writer.write(UNAUTHORIZED)
        else:
            await forward(client_reader, client_writer, open_upstream, lines, headers, local_port)
            return
        await client_writer.drain()
    except (ConnectionError, asyncio.IncompleteReadError, ValueError):
        pass
    finally:
        try:
            client_writer.close()
        except Exception:
            pass


async def forward(client_reader, client_writer, open_upstream, lines, headers, local_port):
    upstream, error = await open_upstream()
    if upstream is None:
        client_writer.write(bad_gateway(error))
        await client_writer.drain()
        return
    up_reader, up_writer = upstream
    up_writer.write(upstream_head(lines, headers, local_port))
    await up_writer.drain()
    # Either side closing ends the exchange: the upstream closes after a plain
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


# ── Upstreams ──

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
