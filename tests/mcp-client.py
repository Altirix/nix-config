"""modules/services/mcp/scripts/mcp-client.py against a stand-in for Switchboard behind the edge."""
import base64
import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading

PNG = b"\x89PNG stand-in"
sessions, calls = set(), []
answers = {"status": None, "full": False}


class Server(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, body=b"", kind="application/json", **headers):
        self.send_response(status)
        for name, value in {"Content-Type": kind, "Content-Length": str(len(body)), **headers}.items():
            self.send_header(name.replace("_", "-"), value)
        self.end_headers()
        self.wfile.write(body)

    def do_DELETE(self):
        sessions.discard(self.headers["Mcp-Session-Id"])
        self.reply(204)

    def do_POST(self):
        m = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if answers["status"]:
            return self.reply(answers["status"], b"refused", Location="/elsewhere")
        if m["method"] == "initialize" and answers["full"]:
            error = {"code": -32005, "message": "the project has 3 of 3 sessions: a, b, c"}
            return self.reply(503, json.dumps({"jsonrpc": "2.0", "id": m["id"], "error": error}).encode())
        if m["method"] == "initialize":
            sid = f"s{len(calls)}"
            calls.append(sid)
            sessions.add(sid)
            return self.result(m, {"protocolVersion": "2025-06-18", "capabilities": {}}, Mcp_Session_Id=sid)
        if self.headers["Mcp-Session-Id"] not in sessions:
            return self.reply(404)
        assert self.headers["MCP-Protocol-Version"] == "2025-06-18"
        if "id" not in m:
            return self.reply(202)
        if m["method"] == "tools/list":
            if "cursor" in m["params"]:
                return self.result(m, {"tools": [{"name": "two", "inputSchema": {"type": "object"}}]})
            return self.result(m, {"tools": [{"name": "one", "description": "First.\nMore.", "inputSchema": {"type": "object"}}], "nextCursor": "x"})
        name, args = m["params"]["name"], m["params"]["arguments"]
        if name == "error":
            return self.result(m, {"content": [{"type": "text", "text": "it broke"}], "isError": True})
        if name == "stream":
            note = {"jsonrpc": "2.0", "method": "notifications/progress", "params": {}}
            end = {"jsonrpc": "2.0", "id": m["id"], "result": {"content": [{"type": "text", "text": "streamed"}]}}
            body = "".join(f"event: message\ndata: {json.dumps(x)}\n\n" for x in (note, end))
            return self.reply(200, body.encode(), "text/event-stream")
        blob = base64.b64encode(PNG).decode()
        return self.result(m, {"content": [
            {"type": "text", "text": json.dumps(args)},
            {"type": "image", "data": blob, "mimeType": "image/png"},
            {"type": "resource", "resource": {"uri": "file:///../../a b.zip", "blob": blob}},
        ]})

    def result(self, m, result, **headers):
        self.reply(200, json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": result}).encode(), **headers)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server)
threading.Thread(target=server.serve_forever, daemon=True).start()
home = tempfile.mkdtemp()
env = {**os.environ, "HOME": home, "MCP_FILES": f"{home}/files", "MCP_URL": f"http://127.0.0.1:{server.server_port}/sb/x/mcp"}
env.pop("XDG_CACHE_HOME", None)


def start(*args):
    return subprocess.Popen([sys.executable, sys.argv[1], *args], env=env, text=True, stdin=subprocess.PIPE,  # noqa: S603
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def run(*args, stdin="", code=0):
    p = start(*args)
    out, err = p.communicate(stdin, timeout=60)
    assert p.returncode == code, (args, p.returncode, out, err)
    return out, err


# Calls at once start one session between them, and later ones stay in it.
for p in [start("tools") for _ in range(4)]:
    assert p.communicate(timeout=60)[0] == "one: First.\ntwo: \n"
assert len(calls) == 1, calls
assert "More." in run("tools", "one")[0]

# Arguments from the command line and from stdin, and files saved inside the folder, whatever the server calls them.
for args, stdin in ((['{"a": 1}'], ""), (["-"], '{"a": 1}')):
    out = run("call", "files", *args, stdin=stdin)[0].splitlines()
    assert json.loads(out[0]) == {"a": 1}
    for line, suffix in zip(out[1:], (".png", ".zip"), strict=True):
        path = line.split(": ", 1)[1]
        assert os.path.dirname(path) == f"{home}/files" and path.endswith(suffix), path
        with open(path, "rb") as f:
            assert f.read() == PNG
assert run("call", "stream")[0] == "streamed\n"
assert run("call", "error", code=1)[0] == "it broke\n"
assert len(calls) == 1, calls

# An ended session: the call goes again in a new one, and says so.
sessions.clear()
out, err = run("call", "stream")
assert out == "streamed\n" and "new one" in err and len(calls) == 2
run("end")
assert not sessions
run("end")

# No session free: it says so with the server's reason, and the next call starts one.
answers["full"] = True
err = run("tools", code=2)[1]
assert "5 minutes" in err and "a, b, c" in err, err
answers["full"] = False
run("tools")
assert len(sessions) == 1

# A refusal says what to look at, and a redirect is not followed.
for status, text in ((401, "network secret"), (403, "scope"), (302, "HTTP 302")):
    answers["status"] = status
    assert text in run("tools", code=2)[1]
answers["status"] = None
assert "not JSON" in run("call", "one", "{", code=2)[1]
run("call", code=2)
print("ok")
