"""The parts of GitHub's API that the ci-runner test needs. octocat/open-* are public, the others private. Every
outsider's run needs an approval, except on octocat/open-lax."""

import json
from http.server import BaseHTTPRequestHandler, HTTPServer


class Api(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.endswith("/actions/permissions/fork-pr-contributor-approval"):
            lax = self.path.startswith("/repos/octocat/open-lax/")
            answer = {"approval_policy": "first_time_contributors" if lax else "all_external_contributors"}
        else:
            answer = {"private": not self.path.startswith("/repos/octocat/open-")}
        known = self.headers["Authorization"] == "Bearer github_pat_test"
        self.send_response(200 if known else 401)
        self.end_headers()
        self.wfile.write(json.dumps(answer).encode())


# Every address: the test also calls it on a private one.
HTTPServer(("0.0.0.0", 8000), Api).serve_forever()  # noqa: S104
