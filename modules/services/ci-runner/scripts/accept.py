"""The forced command of ci-control's ssh key, all that it can do on a CI VM:

list                                    the jobs here and the repos whose long tests kept something, as JSON
start <short|long> <name> <repo> <id>   start a runner, its just-in-time config on stdin
stop <name>                             stop a runner
"""

import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

RUN = Path("/run/ci-runner")
KEEP = Path("/var/lib/ci-runner/keep")
SLICE = Path("/sys/fs/cgroup/runners.slice")
SYSTEMCTL = "/run/current-system/sw/bin/systemctl"

# With "job-" in front it is the job's user, at most 31 characters.
NAME = r"[a-z0-9][a-z0-9-]{0,26}"
REPO = r"[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}"
START = re.compile(rf"start (short|long) ({NAME}) ({REPO}) ([0-9]+)")
STOP = re.compile(rf"stop ({NAME})")


def loaded():
    """Units that systemd still has, so jobs that run, start or end."""
    out = subprocess.run(  # noqa: S603
        [SYSTEMCTL, "list-units", "--all", "--output=json", "ci-job-*"], check=True, capture_output=True, text=True
    ).stdout
    return {unit["unit"] for unit in json.loads(out)}


def busy(unit):
    """The runner starts this program when it gets a job."""
    try:
        pids = (SLICE / unit / "cgroup.procs").read_text().split()
    except OSError:
        return False
    for pid in pids:
        try:
            if Path("/proc", pid, "comm").read_text().strip() == "Runner.Worker":
                return True
        except OSError:
            continue
    return False


def memory(unit):
    """Bytes that a job holds, without the files that the kernel only caches."""
    try:
        lines = (SLICE / unit / "memory.stat").read_text().splitlines()
    except OSError:
        return 0
    return sum(int(line.split()[1]) for line in lines if line.startswith(("anon ", "shmem ")))


def list_jobs():
    units = loaded()
    jobs = []
    for folder in RUN.iterdir():
        try:
            job = json.loads((folder / "job.json").read_text())
        except (OSError, ValueError):
            continue
        unit = f"ci-job-{job['size']}@{folder.name}.service"
        if unit in units:
            job |= {"busy": busy(unit), "memory": memory(unit)}
            jobs.append(job)
        elif time.time() - job["started"] > 30:
            shutil.rmtree(folder, ignore_errors=True)
    # A repo's folder is <owner>__<repo> (prepare.sh).
    kept = [folder.name.replace("__", "/", 1) for folder in KEEP.iterdir()]
    print(json.dumps({"jobs": jobs, "kept": kept}))


def start(size, name, repo, runner):
    config = sys.stdin.read(256 * 1024).strip()
    if not re.fullmatch(r"[A-Za-z0-9+/=]+", config):
        sys.exit("no just-in-time config on stdin")
    os.umask(0o077)
    folder = RUN / name
    folder.mkdir()
    (folder / "jit").write_text(config)
    (folder / "repo").write_text(repo)
    job = {"name": name, "size": size, "repo": repo, "runner": int(runner), "started": int(time.time())}
    (folder / "job.json").write_text(json.dumps(job))
    subprocess.run([SYSTEMCTL, "start", "--no-block", f"ci-job-{size}@{name}.service"], check=True)  # noqa: S603


def stop(name):
    job = json.loads((RUN / name / "job.json").read_text())
    subprocess.run([SYSTEMCTL, "stop", "--no-block", f"ci-job-{job['size']}@{name}.service"], check=True)  # noqa: S603


command = os.environ.get("SSH_ORIGINAL_COMMAND", "")
if command == "list":
    list_jobs()
elif match := START.fullmatch(command):
    start(*match.groups())
elif match := STOP.fullmatch(command):
    stop(match[1])
else:
    sys.exit("not a command of ci-control")
