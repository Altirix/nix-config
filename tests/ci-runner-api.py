"""The parts of GitHub that the ci-runner test needs: the API that ci-control asks, and for the stand-in of the runner's
program the jobs. The test adds jobs with POST /test/add and reads what happened from /test/state."""

import base64
import hashlib
import json
import re
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock

lock = Lock()
jobs = []
runners = {}
seen = {"unchanged": 0}
# octocat/open-* are public. Anyone can open a pull request on open-lax. The token is not for octocat/other.
repos = {
    f"octocat/{name}": {
        "full_name": f"octocat/{name}",
        "private": not name.startswith("open-"),
        "archived": False,
        # ci-control asks seldom about a repo without a push, until it uses the lab.
        "pushed_at": "2020-01-01T00:00:00Z" if name == "two" else time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "has_pull_requests": True,
        "pull_request_creation_policy": "all" if name == "open-lax" else "collaborators_only",
    }
    for name in ["one", "two", "open-mine", "open-lax", "other"]
}


def run_of(job):
    return {
        "id": job["id"],
        "event": job["event"],
        "actor": {"login": job["actor"]},
        "triggering_actor": {"login": job["actor"]},
        "repository": {"full_name": job["repo"]},
        "head_repository": {"full_name": job["head"]},
    }


def get(path):
    if path == "/user/repos":
        return list(repos.values())
    if match := re.fullmatch(r"/repos/([^/]+/[^/]+)", path):
        return repos[match[1]]
    if match := re.fullmatch(r"/repos/([^/]+/[^/]+)/actions/runs/(\d+)/jobs", path):
        return {"jobs": [job for job in jobs if job["id"] == int(match[2])]}
    raise KeyError(path)


def post(path, body):
    if path == "/test/add":
        job = {"event": "push", "actor": "octocat", "head": body["repo"], "labels": ["lab"], "script": "", **body}
        job |= {"id": len(jobs) + 1, "status": "queued", "created_at": "2026-01-01T00:00:00Z"}
        jobs.append(job)
        return job
    if path == "/test/cancel":
        next(job for job in jobs if job["id"] == body["id"])["status"] = "cancelled"
        return {}
    # As GitHub: a runner gets any job of its repo that has its labels, the oldest first.
    if path == "/runner/take":
        runner = runners[body["id"]]
        for job in jobs:
            fits = job["repo"] == runner["repo"] and set(job["labels"]) <= set(runner["labels"])
            if job["status"] == "queued" and fits and not job.get("held"):
                job |= {"status": "in_progress", "runner": runner["name"]}
                runner["busy"] = True
                return job
        return {}
    if path == "/runner/done":
        next(job for job in jobs if job["id"] == body["id"])["status"] = "completed"
        return {}
    if match := re.fullmatch(r"/repos/([^/]+/[^/]+)/actions/runners/generate-jitconfig", path):
        if match[1] == "octocat/other":
            return None
        number = len(runners) + 100
        runners[number] = {"id": number, "repo": match[1], "busy": False, **body}
        config = {"id": number, "repo": match[1]}
        return {"runner": {"id": number}, "encoded_jit_config": base64.b64encode(json.dumps(config).encode()).decode()}
    raise KeyError(path)


class Api(BaseHTTPRequestHandler):
    def answer(self, code, body=None, etag=None):
        self.send_response(code)
        if etag:
            self.send_header("ETag", etag)
        text = b"" if body is None else json.dumps(body).encode()
        self.send_header("Content-Length", str(len(text)))
        self.end_headers()
        self.wfile.write(text)

    def known(self):
        return (
            self.path.startswith(("/test/", "/runner/")) or self.headers["Authorization"] == "Bearer github_pat_test"
        )

    def do_GET(self):
        path, _, query = self.path.partition("?")
        if not self.known():
            return self.answer(401)
        with lock:
            if path == "/test/state":
                return self.answer(200, {"jobs": jobs, "runners": runners, **seen})
            if path.endswith("/actions/runs"):
                repo, status = path.removeprefix("/repos/").removesuffix("/actions/runs"), query.split("&")[0][7:]
                body = {"workflow_runs": [run_of(job) for job in jobs if job["repo"] == repo and job["status"] == status]}
            else:
                body = get(path)
            etag = f'"{hashlib.sha256(json.dumps(body).encode()).hexdigest()}"'
            if self.headers["If-None-Match"] == etag:
                seen["unchanged"] += 1
                return self.answer(304, etag=etag)
            return self.answer(200, body, etag)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if not self.known():
            return self.answer(401)
        with lock:
            result = post(self.path, body)
        return self.answer(403) if result is None else self.answer(200, result)

    def do_DELETE(self):
        with lock:
            runner = runners[int(self.path.rsplit("/", 1)[1])]
            if runner["busy"]:
                return self.answer(422)
            runner["removed"] = True
        return self.answer(204)

    def log_message(self, *args):
        pass


# Every address: the test also calls it on a private one.
ThreadingHTTPServer(("0.0.0.0", 8000), Api).serve_forever()  # noqa: S104
