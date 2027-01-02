"""What ci-control starts, where and in which order (modules/services/ci-control), without GitHub and without VMs."""

import importlib.util
import os
import sys
import tempfile
import time

folder = tempfile.mkdtemp()
os.environ.update(STATE_DIRECTORY=folder, RUNTIME_DIRECTORY=folder, CREDENTIALS_DIRECTORY=folder)
spec = importlib.util.spec_from_file_location("ci_control", sys.argv[1])
ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci)

# As hosts/virtual/ci-1 to ci-3.
VMS = {"ci-1": 14, "ci-2": 14, "ci-3": 14}
clock = time.time()


def control(vms=VMS):
    c = ci.Control(
        {
            "apiUrl": "",
            "ssh": "",
            "authors": ["octocat"],
            "shortReserve": 3,
            "vms": {
                name: {"address": "", "memory": memory, "reserve": {"short": 3, "long": 7}} for name, memory in vms.items()
            },
        },
        "",
    )
    for vm in c.vms:
        vm.up = True
    c.started = []

    def start(vm, job):
        c.started.append((vm.name, job["repo"], job["size"]))
        vm.jobs.append({**job, "busy": True})

    c.start = start
    return c


def wait(c, *jobs):
    """Jobs as (repo, size, seconds ago)."""
    c.waiting = {}
    for number, (repo, size, ago) in enumerate(jobs):
        c.waiting.setdefault(repo, []).append({"id": number, "repo": repo, "size": size, "since": clock - ago})


def vm(c, name):
    return next(vm for vm in c.vms if vm.name == name)


# Many jobs of one repo use all VMs, and no more than their memory.
c = control()
wait(c, *[("a", "short", 0)] * 40)
c.start_runners()
assert {v.name: len(v.jobs) for v in c.vms} == {"ci-1": 4, "ci-2": 4, "ci-3": 4}, c.started

# Long tests leave room for a short job on each VM, and those of one repo are on different VMs.
c = control()
wait(c, *[("a", "long", 0)] * 5, *[("b", "long", 0)] * 5)
c.start_runners()
assert {v.name: len(v.jobs) for v in c.vms} == {"ci-1": 1, "ci-2": 1, "ci-3": 1}, c.started
for v in c.vms:
    assert v.memory - v.used("long") >= 3, v.name
    assert len({job["repo"] for job in v.jobs}) == len(v.jobs), v.name

# A long test goes to the VM with what its last run kept, though another has more room.
c = control()
vm(c, "ci-3").kept = ["a"]
vm(c, "ci-3").jobs = [{"repo": "b", "size": "short", "busy": True}]
wait(c, ("a", "long", 0))
c.start_runners()
assert c.started == [("ci-3", "a", "long")], c.started

# A long test that needs nearly the whole VM: no short job is put beside it, but on the other VM.
c = control({"ci-1": 14, "ci-2": 14})
vm(c, "ci-1").jobs = [{"repo": "a", "size": "long", "busy": True, "memory": 12 * 2**30}]
wait(c, *[("b", "short", 0)] * 9)
c.start_runners()
assert {name for name, _, _ in c.started} == {"ci-2"}, c.started

# A busy repo does not keep the others waiting, even when its jobs are older.
c = control({"ci-1": 6})
wait(c, *[("a", "short", 100)] * 5, ("b", "short", 1))
c.start_runners()
assert [repo for _, repo, _ in c.started] == ["a", "b"], c.started

# Short jobs don't take the room that a long test has waited for.
c = control({"ci-1": 14})
vm(c, "ci-1").jobs = [{"repo": "a", "size": "short", "busy": True}] * 3
wait(c, ("b", "long", 60), ("a", "short", 0))
c.start_runners()
assert c.started == [("ci-1", "a", "short")], c.started
c = control({"ci-1": 14})
vm(c, "ci-1").jobs = [{"repo": "a", "size": "short", "busy": True}] * 3
wait(c, ("b", "long", ci.PATIENCE + 60), ("a", "short", 0))
c.start_runners()
assert c.started == [], c.started

# A runner that waits for a job counts for one, a busy one does not. A VM that is down gets nothing.
c = control({"ci-1": 14, "ci-2": 22})
vm(c, "ci-2").up = False
vm(c, "ci-1").jobs = [{"repo": "a", "size": "short", "busy": False}, {"repo": "a", "size": "short", "busy": True}]
wait(c, ("a", "short", 1), ("a", "short", 1))
c.start_runners()
assert c.started == [("ci-1", "a", "short")], c.started

# Whose jobs count.
own = {
    "event": "pull_request",
    "repository": {"full_name": "octocat/a"},
    "head_repository": {"full_name": "octocat/a"},
    "actor": {"login": "octocat"},
    "triggering_actor": {"login": "octocat"},
}
assert c.own(own)
for change in [
    {"head_repository": {"full_name": "mallory/a"}},
    {"head_repository": None},
    {"actor": {"login": "mallory"}},
    {"actor": None},
    {"triggering_actor": {"login": "mallory"}},
    {"event": "pull_request_target"},
    {"event": "issue_comment"},
]:
    assert not c.own({**own, **change}), change

# Which labels. A job for GitHub's runners or another kind of machine is not for the lab.
assert c.size_of(["lab"]) == "short"
assert c.size_of(["self-hosted", "linux", "lab-long"]) == "long"
for labels in [["ubuntu-24.04"], ["lab", "gpu"], ["self-hosted"], []]:
    assert c.size_of(labels) is None, labels
print("ok")
