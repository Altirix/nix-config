"""GitHub's `GET /repos/{owner}/{repo}` for the ci-runner test: octocat/open is public, the others are private."""

import json
from http.server import BaseHTTPRequestHandler, HTTPServer


class Api(BaseHTTPRequestHandler):
    def do_GET(self):
        known = self.headers["Authorization"] == "Bearer github_pat_test"
        self.send_response(200 if known else 401)
        self.end_headers()
        self.wfile.write(json.dumps({"private": self.path != "/repos/octocat/open"}).encode())


# Every address: the test also calls it on a private one.
HTTPServer(("0.0.0.0", 8000), Api).serve_forever()  # noqa: S104
