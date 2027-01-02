#!/usr/bin/env python3
"""The tools of one MCP server from a shell, for a cloud session that can't load the server itself.

mcp-client tools                          lists the tools
mcp-client tools <tool>                   one tool: its description and arguments
mcp-client call <tool> ['<json>' | -]     calls it with a JSON object, `-` reads that from stdin
mcp-client end                            ends the session, so that another one can have its place

The endpoint is $MCP_URL, else the line in /etc/mcp-client.url. The calls share one session, so a tool sees what the one
before it did. Text goes to stdout. Images and other files are saved in $MCP_FILES (/tmp/mcp-files), and their paths are
printed. The exit code is 1 when a tool reports an error, 2 when the call did not get through.

It holds no key: the cloud environment's network secret adds it to each request, outside the session.
"""
import base64
import contextlib
import fcntl
import hashlib
import json
import mimetypes
import os
import re
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

URL_FILE = Path("/etc/mcp-client.url")
VERSION = "2025-06-18"
# Above the edge's 1h for a call, so that its answer comes first.
TIMEOUT = 3700
HINTS = {
    401: "No key, or a wrong one. Is the scope key a network secret of this cloud environment, and is 'Sign-in only' off?",
    403: "The key's scope does not hold this project.",
    429: "Too many requests. Wait a minute.",
}
# Switchboard's code for a project with all its sessions in use, and what it does then.
SESSION_LIMIT = -32005
FULL = ("All sessions of this project are in use, nothing ran. A new one takes the place of one that was idle for 5"
        " minutes, so try again then. Retrying sooner doesn't help.")


class Failed(Exception):
    """A request that did not get an answer from a tool."""

    def __init__(self, text, status=None):
        super().__init__(text)
        self.status = status


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """A redirect would turn the POST into a GET, and could lead to another host."""

    def redirect_request(self, *_):
        return None


opener = urllib.request.build_opener(NoRedirect)


def events(response):
    """The JSON messages of an event stream."""
    data = []
    for raw in response:
        line = raw.decode().rstrip("\r\n")
        if line.startswith("data:"):
            data.append(line[5:].removeprefix(" "))
        elif not line and data:
            yield json.loads("\n".join(data))
            data = []
    if data:
        yield json.loads("\n".join(data))


class Client:
    def __init__(self, url):
        self.url = url
        folder = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "mcp-client"
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.state = folder / (hashlib.sha256(url.encode()).hexdigest()[:16] + ".json")

    def saved(self):
        try:
            return json.loads(self.state.read_text())
        except (OSError, ValueError):
            return None

    @contextlib.contextmanager
    def locked(self):
        """Two calls at once must not each start a session."""
        with open(self.state.with_suffix(".lock"), "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            yield

    def send(self, message, session=None, method="POST"):
        headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream",
                   "User-Agent": "mcp-client"}
        if session:
            headers |= {"Mcp-Session-Id": session["id"], "MCP-Protocol-Version": session["version"]}
            headers = {k: v for k, v in headers.items() if v}
        body = json.dumps(message).encode() if message else None
        request = urllib.request.Request(self.url, data=body, headers=headers, method=method)  # noqa: S310
        try:
            with opener.open(request, timeout=TIMEOUT) as response:
                return self.answer(response, message), response.headers.get("Mcp-Session-Id")
        except urllib.error.HTTPError as e:
            text, code = e.read(65536).decode(errors="replace").strip(), None
            with contextlib.suppress(ValueError, KeyError, TypeError):
                error = json.loads(text)["error"]
                text, code = error["message"], error["code"]
            hint = FULL if code == SESSION_LIMIT else HINTS.get(e.code, "")
            raise Failed("\n".join(x for x in (f"HTTP {e.code} from {self.url}", hint, text[:2000]) if x), e.code) from e
        except (OSError, ValueError) as e:
            raise Failed(f"no answer from {self.url}: {e}") from e

    @staticmethod
    def answer(response, message):
        if not message or "id" not in message:
            return None
        if response.headers.get_content_type() == "text/event-stream":
            messages = events(response)
        else:
            found = json.load(response)
            messages = found if isinstance(found, list) else [found]
        for m in messages:
            if m.get("id") == message["id"] and ("result" in m or "error" in m):
                return m
        raise Failed("the server closed the connection without an answer")

    def start(self):
        params = {"protocolVersion": VERSION, "capabilities": {}, "clientInfo": {"name": "mcp-client", "version": "1"}}
        answer, sid = self.send({"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": params})
        result = self.result(answer)
        session = {"id": sid, "version": result.get("protocolVersion", VERSION)}
        # Saved first: a session that the next call doesn't know of would hold one of the project's few places.
        fresh = self.state.with_suffix(".new")
        fresh.write_text(json.dumps(session))
        fresh.replace(self.state)
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"}, session)
        if result.get("instructions"):
            print(result["instructions"], file=sys.stderr)
        return session

    @staticmethod
    def result(answer):
        if "error" in answer:
            raise Failed(f"error {answer['error'].get('code')}: {answer['error'].get('message')}")
        return answer["result"]

    def request(self, method, params):
        message = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
        with self.locked():
            session = self.saved() or self.start()
        try:
            return self.result(self.send(message, session)[0])
        except Failed as e:
            # 404 is an ended session: the server did not run the call, so it can go again in a new one.
            if e.status != 404:
                raise
        with self.locked():
            current = self.saved()
            if not current or current["id"] == session["id"]:
                print("The session had ended, this is a new one. Work that was not saved in the old one is not in it.",
                      file=sys.stderr)
                current = self.start()
        return self.result(self.send(message, current)[0])

    def tools(self):
        found, cursor = [], None
        while True:
            page = self.request("tools/list", {"cursor": cursor} if cursor else {})
            found += page["tools"]
            cursor = page.get("nextCursor")
            if not cursor:
                return found

    def end(self):
        with self.locked():
            session = self.saved()
            if session and session["id"]:
                try:
                    self.send(None, session, "DELETE")
                except Failed as e:
                    if e.status not in (404, 405):
                        raise
            self.state.unlink(missing_ok=True)


def save(data, mime, name):
    """Saves a file of a result under a name of its own."""
    folder = Path(os.environ.get("MCP_FILES", "/tmp/mcp-files"))  # noqa: S108
    folder.mkdir(parents=True, exist_ok=True)
    stem, suffix = os.path.splitext(re.sub(r"[^\w.-]", "_", name.rsplit("/", 1)[-1]).lstrip("."))
    suffix = suffix or mimetypes.guess_extension(mime or "") or ".bin"
    prefix = f"{time.strftime('%H%M%S')}-{stem[:60] or 'result'}-"
    with tempfile.NamedTemporaryFile(dir=folder, prefix=prefix, suffix=suffix, delete=False) as f:
        f.write(base64.b64decode(data))
    print(f"saved {mime or 'file'}: {f.name}")


def show(result, tool):
    content = result.get("content") or []
    for item in content:
        match item.get("type"):
            case "text":
                print(item["text"])
            case "image" | "audio":
                save(item["data"], item.get("mimeType"), tool)
            case "resource" if "blob" in item["resource"]:
                save(item["resource"]["blob"], item["resource"].get("mimeType"), item["resource"].get("uri", tool))
            case "resource":
                print(item["resource"].get("text", ""))
            case _:
                print(json.dumps(item))
    if not content and "structuredContent" in result:
        print(json.dumps(result["structuredContent"], indent=2))
    return 1 if result.get("isError") else 0


def main(args):
    url = os.environ.get("MCP_URL") or (URL_FILE.read_text().strip() if URL_FILE.exists() else "")
    if not url or not args:
        print(__doc__ if url else f"{__doc__}\nNo endpoint: set MCP_URL or write it to {URL_FILE}.", file=sys.stderr)
        return 2
    client = Client(url)
    match args:
        case ["tools"]:
            for tool in client.tools():
                lines = (tool.get("description") or "").strip().splitlines()
                print(f"{tool['name']}: {lines[0] if lines else ''}")
        case ["tools", name]:
            tool = next((t for t in client.tools() if t["name"] == name), None)
            if not tool:
                raise Failed(f"no tool {name}, see: mcp-client tools")
            print(tool.get("description") or "")
            print(json.dumps(tool["inputSchema"], indent=2))
        case ["call", name, *rest] if len(rest) < 2:
            text = (sys.stdin.read() if rest == ["-"] else rest[0]) if rest else "{}"
            try:
                arguments = json.loads(text)
            except ValueError as e:
                raise Failed(f"the arguments are not JSON: {e}") from e
            if not isinstance(arguments, dict):
                raise Failed("the arguments must be a JSON object")
            return show(client.request("tools/call", {"name": name, "arguments": arguments}), name)
        case ["end"]:
            client.end()
        case _:
            print(__doc__, file=sys.stderr)
            return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Failed as failure:
        print(f"mcp-client: {failure}", file=sys.stderr)
        sys.exit(2)
