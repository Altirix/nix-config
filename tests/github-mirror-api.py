"""The parts of GitHub that the github-mirror test needs: the list of the token's repos, one on each page, and git over
http. Its repos are the directories in the one it gets as argument."""

import base64
import json
import os
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

root = Path(sys.argv[1])
TOKEN = "github_pat_test"  # noqa: S105
BASIC = "Basic " + base64.b64encode(f"x-access-token:{TOKEN}".encode()).decode()


class GitHub(BaseHTTPRequestHandler):
    def answer(self, status, headers, body):
        self.send_response(status)
        for name, value in headers:
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path.startswith("/git/"):
            self.git(url)
        elif self.headers["Authorization"] != f"Bearer {TOKEN}":
            self.answer(401, [], b"")
        else:
            page = int(parse_qs(url.query)["page"][0])
            names = sorted(path.stem for path in root.glob("*.git"))[page - 1 : page]
            repos = [{"full_name": f"octocat/{name}", "default_branch": "main"} for name in names]
            self.answer(200, [], json.dumps(repos).encode())

    def do_POST(self):
        self.git(urlsplit(self.path))

    def git(self, url):
        if self.headers["Authorization"] != BASIC:
            self.answer(401, [("WWW-Authenticate", 'Basic realm="GitHub"')], b"")
            return
        body = self.rfile.read(int(self.headers["Content-Length"] or 0))
        env = {
            **os.environ,
            "GIT_PROJECT_ROOT": str(root.parent),
            "GIT_HTTP_EXPORT_ALL": "1",
            "GIT_CONFIG_COUNT": "1",
            "GIT_CONFIG_KEY_0": "safe.directory",
            "GIT_CONFIG_VALUE_0": "*",
            "PATH_INFO": url.path.removeprefix("/git"),
            "QUERY_STRING": url.query,
            "REQUEST_METHOD": self.command,
            "CONTENT_TYPE": self.headers["Content-Type"] or "",
            "CONTENT_LENGTH": str(len(body)),
            "HTTP_CONTENT_ENCODING": self.headers["Content-Encoding"] or "",
            "GIT_PROTOCOL": self.headers["Git-Protocol"] or "",
        }
        out = subprocess.run(["git", "http-backend"], input=body, env=env, stdout=subprocess.PIPE, check=True).stdout  # noqa: S607
        head, _, content = out.partition(b"\r\n\r\n")
        headers = [line.split(": ", 1) for line in head.decode().split("\r\n")]
        status = next((int(value.split()[0]) for name, value in headers if name == "Status"), 200)
        self.answer(status, [h for h in headers if h[0] != "Status"], content)


HTTPServer(("127.0.0.1", 8000), GitHub).serve_forever()
