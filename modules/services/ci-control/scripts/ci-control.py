"""Hands GitHub's waiting jobs to the CI VMs (README.md).

Every round it asks GitHub which jobs wait for one of the lab's labels, and the VMs what they run. For each job that has
no runner yet, it gets a just-in-time config from GitHub, good for one job, and starts a runner with it on a VM with
room. It keeps nothing that a restart would lose: what runs, the VMs say.
"""

import calendar
import json
import os
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROUND = 15
# Repos that did not use the lab yet, and had no push in the last day.
QUIET_ROUND = 300
# A runner whose job is gone, for example cancelled, is taken back.
IDLE = 180
# A long test that waited this long gets the next free room, before short jobs.
PATIENCE = 1800
# A repo that got no runner is asked about again.
REFUSED = 3600

LABELS = {"short": "lab", "long": "lab-long"}
# GitHub's own labels of every such runner.
SELF_HOSTED = ["self-hosted", "Linux", "X64"]
# These need write access to the repo. For a pull request the branch counts too.
EVENTS = {"push", "workflow_dispatch", "schedule", "pull_request"}


def log(message):
    print(message, flush=True)


def when(stamp):
    return calendar.timegm(time.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ")) if stamp else 0


class GitHub:
    def __init__(self, url, token):
        self.url = url
        self.token = token
        # What it said last and when, by path. Asking again costs nothing of the hourly limit when nothing changed.
        self.known = {}
        self.remaining = 5000

    def call(self, method, path, body=None):
        headers = {
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {self.token}",
            "User-Agent": "ci-control",
            "X-GitHub-Api-Version": "2022-11-28",
        }
        if method == "GET" and path in self.known:
            headers["If-None-Match"] = self.known[path][0]
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(self.url + path, data, headers, method=method)  # noqa: S310
        try:
            with urllib.request.urlopen(request, timeout=20) as answer:  # noqa: S310
                self.remaining = int(answer.headers.get("X-RateLimit-Remaining", self.remaining))
                text = answer.read()
                result = json.loads(text) if text else None
                if method == "GET" and answer.headers.get("ETag"):
                    self.known[path] = (answer.headers["ETag"], result, time.time())
                return result
        except urllib.error.HTTPError as error:
            if error.code == 304:
                etag, result, _ = self.known[path]
                self.known[path] = (etag, result, time.time())
                return result
            self.remaining = int(error.headers.get("X-RateLimit-Remaining", self.remaining))
            raise

    def not_for_token(self, error):
        """An answer about this repo alone. The limits on calls are a 403 too."""
        return error.code in (403, 404) and self.remaining > 0 and not error.headers.get("Retry-After")

    def get(self, path):
        return self.call("GET", path)

    def pages(self, path, key=None):
        page = 1
        while True:
            answer = self.get(f"{path}{'&' if '?' in path else '?'}per_page=100&page={page}")
            items = answer[key] if key else answer
            yield from items
            if len(items) < 100:
                return
            page += 1

    def forget(self):
        """Drops what no round asked for in the last hour."""
        old = time.time() - 3600
        self.known = {path: answer for path, answer in self.known.items() if answer[2] > old}


class Vm:
    def __init__(self, name, settings, ssh):
        self.name = name
        self.memory = settings["memory"]
        self.reserve = settings["reserve"]
        self.jobs = []
        self.kept = []
        self.up = None
        state, runtime, credentials = (
            os.environ[name] for name in ("STATE_DIRECTORY", "RUNTIME_DIRECTORY", "CREDENTIALS_DIRECTORY")
        )
        options = {
            "BatchMode": "yes",
            "ConnectTimeout": "5",
            "ControlMaster": "auto",
            "ControlPath": f"{runtime}/{name}",
            "ControlPersist": "60",
            "IdentitiesOnly": "yes",
            "ServerAliveInterval": "10",
            # The first connection notes the VM's key, a later change is refused.
            "StrictHostKeyChecking": "accept-new",
            "UserKnownHostsFile": f"{state}/known_hosts",
        }
        self.ssh = [ssh, "-F", "none", "-i", f"{credentials}/id"]
        for option, value in options.items():
            self.ssh += ["-o", f"{option}={value}"]
        self.ssh += [f"ci-control@{settings['address']}"]

    def run(self, command, text=""):
        result = subprocess.run(  # noqa: S603
            [*self.ssh, command], input=text, capture_output=True, text=True, timeout=30
        )
        if result.returncode != 0:
            raise OSError(result.stderr.strip() or f"exit code {result.returncode}")
        return result.stdout

    def refresh(self):
        try:
            answer = json.loads(self.run("list"))
            self.jobs, self.kept, up = answer["jobs"], answer["kept"], True
        except (OSError, ValueError, subprocess.TimeoutExpired) as error:
            self.jobs, up = [], False
            if self.up is not False:
                log(f"{self.name}: no answer: {error}")
        if up and not self.up:
            log(f"{self.name}: ready")
        self.up = up

    def used(self, *sizes):
        """In GiB: what is counted for each job, or what it really holds when that is more."""
        return sum(
            max(self.reserve[job["size"]], job.get("memory", 0) / 2**30) for job in self.jobs if job["size"] in sizes
        )


class Control:
    def __init__(self, settings, token):
        self.github = GitHub(settings["apiUrl"], token)
        self.authors = set(settings["authors"])
        self.short_reserve = settings["shortReserve"]
        self.vms = [Vm(name, vm, settings["ssh"]) for name, vm in settings["vms"].items()]
        self.repos = {}
        self.repos_at = 0
        self.asked = {}
        # Waiting jobs of each repo, as of when it was last asked.
        self.waiting = {}
        self.refused = {}
        self.told = set()
        self.users_file = Path(os.environ["STATE_DIRECTORY"], "repos.json")
        try:
            self.users = set(json.loads(self.users_file.read_text()))
        except (OSError, ValueError):
            self.users = set()

    def once(self, key, message):
        if key not in self.told:
            self.told.add(key)
            log(message)

    # What GitHub has.

    def refresh_repos(self):
        if time.time() - self.repos_at < 60:
            return
        listed = self.github.pages("/user/repos?affiliation=owner&sort=pushed")
        self.repos = {repo["full_name"]: repo for repo in listed if not repo["archived"]}
        self.repos_at = time.time()

    def own(self, run):
        """Outside code never gets a runner: another repo's branch, another account, an event that outsiders set off."""
        who = {(run.get("actor") or {}).get("login"), (run.get("triggering_actor") or {}).get("login")}
        return (
            run["event"] in EVENTS
            and (run.get("head_repository") or {}).get("full_name") == run["repository"]["full_name"]
            and who <= self.authors
        )

    def jobs_of(self, repo):
        for status in ("queued", "in_progress"):
            for run in self.github.pages(f"/repos/{repo}/actions/runs?status={status}", "workflow_runs"):
                own = self.own(run)
                for job in self.github.pages(f"/repos/{repo}/actions/runs/{run['id']}/jobs?filter=latest", "jobs"):
                    size = self.size_of(job["labels"])
                    if job["status"] != "queued" or not size:
                        continue
                    if own:
                        yield {"id": job["id"], "repo": repo, "size": size, "since": when(job["created_at"])}
                    else:
                        self.once(job["id"], f"{repo}: no runner for job {job['id']}, not from its own branches or accounts")

    @staticmethod
    def size_of(labels):
        asked = {label.lower() for label in labels} - {label.lower() for label in SELF_HOSTED}
        return next((size for size, label in LABELS.items() if asked == {label}), None)

    def refresh_jobs(self):
        now = time.time()
        for repo, about in self.repos.items():
            active = repo in self.users or now - when(about["pushed_at"]) < 86400
            if not active and now - self.asked.get(repo, 0) < QUIET_ROUND:
                continue
            self.asked[repo] = now
            try:
                self.waiting[repo] = list({job["id"]: job for job in self.jobs_of(repo)}.values())
            except urllib.error.HTTPError as error:
                # Rate limits and an expired token stop the round, a repo that the token is not for doesn't.
                if not self.github.not_for_token(error):
                    raise
                self.waiting[repo] = []
                self.once((repo, error.code), f"{repo}: can't read its jobs: {error.code}")
            if self.waiting[repo] and repo not in self.users:
                self.users.add(repo)
                self.users_file.write_text(json.dumps(sorted(self.users)))
        self.waiting = {repo: jobs for repo, jobs in self.waiting.items() if repo in self.repos}

    def closed(self, repo):
        """A public repo needs GitHub's own guard too: only collaborators open pull requests."""
        about = self.github.get(f"/repos/{repo}")
        if about["private"] or about.get("pull_request_creation_policy") == "collaborators_only":
            return True
        return about.get("has_pull_requests") is False

    # What gets a runner.

    def without_runner(self):
        """Waiting jobs, less one for each runner of that repo and size that has no job yet."""
        idle = {}
        for vm in self.vms:
            for job in vm.jobs:
                if not job["busy"]:
                    key = job["repo"], job["size"]
                    idle[key] = idle.get(key, 0) + 1
        jobs = []
        for waiting in self.waiting.values():
            for job in sorted(waiting, key=lambda job: job["since"]):
                key = job["repo"], job["size"]
                if idle.get(key, 0) > 0:
                    idle[key] -= 1
                else:
                    jobs.append(job)
        return jobs, idle

    def held(self, repo):
        """Memory that a repo's jobs hold, so that a busy repo does not keep the others waiting."""
        return sum(vm.reserve[job["size"]] for vm in self.vms for job in vm.jobs if job["repo"] == repo)

    def room(self, vm, job):
        need = vm.reserve[job["size"]]
        if not vm.up or vm.used("short", "long") + need > vm.memory:
            return False
        if job["size"] == "short":
            return True
        # Two long tests of one repo would share its folder.
        if any(other["size"] == "long" and other["repo"] == job["repo"] for other in vm.jobs):
            return False
        return vm.used("long") + need <= vm.memory - self.short_reserve

    def choose(self, job, saved):
        """The VM with the most room left. A long test goes first to one that has what its last run kept."""
        fits = [vm for vm in self.vms if self.room(vm, job) and not (job["size"] == "short" and vm in saved)]
        kept = [vm for vm in fits if job["size"] == "long" and job["repo"] in vm.kept]
        return max(kept or fits, key=lambda vm: vm.memory - vm.used("short", "long"), default=None)

    def start_runners(self):
        jobs, _ = self.without_runner()
        now = time.time()
        jobs = [job for job in jobs if now - self.refused.get(job["repo"], 0) > REFUSED]
        # VMs that a long test waits for: short jobs would take each bit of room as it comes free.
        saved = []
        while jobs:

            def turn(job):
                return (not late(job), job["size"] == "long", self.held(job["repo"]), job["since"])

            def late(job):
                return job["size"] == "long" and now - job["since"] > PATIENCE

            job = min(jobs, key=turn)
            jobs.remove(job)
            vm = self.choose(job, saved)
            if vm:
                self.start(vm, job)
            elif late(job):
                able = [
                    vm
                    for vm in self.vms
                    if vm.up and vm.used("long") + vm.reserve["long"] <= vm.memory - self.short_reserve
                ]
                if able:
                    saved.append(min(able, key=lambda vm: vm.used("short")))

    def start(self, vm, job):
        repo, size = job["repo"], job["size"]
        name = f"{vm.name}-{secrets.token_hex(4)}"
        try:
            if not self.closed(repo):
                self.refused[repo] = time.time()
                log(f"{repo}: no runner, it is public and anyone can open a pull request (README.md, Set up)")
                return
            body = {
                "name": name,
                "runner_group_id": 1,
                "labels": [*SELF_HOSTED, LABELS[size]],
                "work_folder": "_work",
            }
            config = self.github.call("POST", f"/repos/{repo}/actions/runners/generate-jitconfig", body)
        except urllib.error.HTTPError as error:
            if not self.github.not_for_token(error):
                raise
            self.refused[repo] = time.time()
            log(f"{repo}: no runner, the token is not for it: {error.code}")
            return
        runner = config["runner"]["id"]
        try:
            vm.run(f"start {size} {name} {repo} {runner}", config["encoded_jit_config"])
        except (OSError, subprocess.TimeoutExpired) as error:
            log(f"{vm.name}: did not start {name}: {error}")
            vm.up = False
            self.unregister(repo, runner)
            return
        log(f"{repo}: {name}, {size}")
        vm.jobs.append(
            {"name": name, "size": size, "repo": repo, "runner": runner, "started": time.time(), "busy": False}
        )

    # What is taken back.

    def unregister(self, repo, runner):
        """False when the runner has a job after all."""
        try:
            self.github.call("DELETE", f"/repos/{repo}/actions/runners/{runner}")
        except urllib.error.HTTPError as error:
            return error.code == 404
        return True

    def stop_idle(self):
        _, spare = self.without_runner()
        for vm in self.vms:
            for job in list(vm.jobs):
                key = job["repo"], job["size"]
                if job["busy"] or not spare.get(key) or time.time() - job["started"] < IDLE:
                    continue
                spare[key] -= 1
                if self.unregister(job["repo"], job["runner"]):
                    # It is still listed until the VM has stopped it.
                    self.once(job["name"], f"{job['repo']}: {job['name']} is not needed any more")
                    vm.run(f"stop {job['name']}")

    def round(self):
        self.refresh_repos()
        for vm in self.vms:
            vm.refresh()
        self.refresh_jobs()
        self.stop_idle()
        self.start_runners()
        self.github.forget()


def main():
    settings = json.loads(Path(sys.argv[1]).read_text())
    token = Path(os.environ["CREDENTIALS_DIRECTORY"], "token").read_text().strip()
    control = Control(settings, token)
    pause = ROUND
    while True:
        started = time.time()
        try:
            control.round()
            # Few calls left this hour.
            pause = ROUND if control.github.remaining > 1000 else 120
        except urllib.error.HTTPError as error:
            log(f"GitHub: {error.code} for {error.url}")
            pause = max(60, min(3600, int(error.headers.get("Retry-After") or 0)))
        except (OSError, ValueError, subprocess.TimeoutExpired) as error:
            log(f"this round failed: {error}")
            pause = 60
        time.sleep(max(1, pause - (time.time() - started)))


if __name__ == "__main__":
    main()
