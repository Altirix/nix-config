import json
import shlex

expected = {
    "finds a folder of another job": "no",
    "finds a temporary file of the last job": "no",
    "finds a process of the last job": "no",
    "lists what ci-control handed over": "no",
    "lists the repos that keep something": "no",
    "is root through sudo": "no",
    "starts a unit": "no",
    "reaches loopback": "yes",
    "reaches a private address": "no",
    "adds to the nix store": "yes",
}


def post(path, body):
    return json.loads(ci.succeed(f"curl -sf --json {shlex.quote(json.dumps(body))} http://127.0.0.1:8000{path}"))


def add(repo, **job):
    return post("/test/add", {"repo": f"octocat/{repo}", **job})["id"]


def state():
    return json.loads(ci.succeed("curl -sf http://127.0.0.1:8000/test/state"))


def journal():
    return ci.succeed("journalctl -u 'ci-job-*' -o cat --no-pager")


def wait_for(machine, unit, line):
    machine.wait_until_succeeds(f"journalctl -u '{unit}' -o cat | grep -F {shlex.quote(line)}", timeout=600)


# As ci-control does, with its key.
ssh = "ssh -4 -o BatchMode=yes -o StrictHostKeyChecking=no -i /etc/test-key"


def done(number):
    wait_for(ci, "ci-job-*", f"job {number}: done")


def answers(number):
    lines = [line.removeprefix(f"job {number}: ") for line in journal().splitlines() if line.startswith(f"job {number}: ")]
    return dict(line.split(": ") for line in lines if ": " in line)


start_all()
ci.wait_for_unit("multi-user.target")
ci.wait_for_open_port(8000)
control.wait_for_unit("multi-user.target")

with subtest("nothing starts without the token, but the ssh key is there"):
    assert control.get_unit_property("ci-control", "ConditionResult") == "no"
    control.succeed("ssh-keygen -y -f /var/lib/ci-control-token/id")

first = add("one", script="look")
second = add("one", script="look")

# As README.md, Set up, says. The key is one that the CI VM knows.
control.succeed("install -m 600 /etc/test-key /var/lib/ci-control-token/id")
control.succeed("printf github_pat_test | install -m 600 /dev/stdin /var/lib/ci-control-token/token")
control.succeed("systemctl start ci-control")

with subtest("a waiting job gets a runner, and the job can only reach what it should"):
    for number in [first, second]:
        done(number)
        found = answers(number)
        assert expected.items() <= found.items(), found
    assert answers(first)["user"] != answers(second)["user"], journal()
    assert all(runner["labels"] == ["self-hosted", "Linux", "X64", "lab"] for runner in state()["runners"].values())

with subtest("a job over its limit loses the process that wants too much, and goes on"):
    assert answers(first)["uses 400 MB"] == "no", journal()

with subtest("nothing is left of a job"):
    ci.wait_until_succeeds("test -z \"$(ls /run/ci-runner /var/lib/private/ci-job | grep '^ci-')\"")
    ci.fail("pgrep -x left-behind")
    assert "failed" not in ci.succeed("systemctl list-units --all 'ci-job-*'")

# Its runner waits in vain, and the test looks at the end.
cancelled = add("one", held=True)
wait_for(ci, "ci-job-short@*", "waits for a job of octocat/one")
control.wait_until_succeeds("test $(journalctl -u ci-control -o cat | grep -c 'octocat/one: ci-.*short') = 3", timeout=120)
post("/test/cancel", {"id": cancelled})

with subtest("a long test finds what its repo's last one kept, and not another repo's"):
    other = add("two", script="look", labels=["self-hosted", "lab-long"])
    done(other)
    a = add("one", script="look", labels=["lab-long"])
    done(a)
    b = add("one", script="look", labels=["lab-long"])
    done(b)
    assert [answers(number)["finds what a long test kept"] for number in [other, a, b]] == ["no", "no", "yes"]
    assert answers(b)["reads what another repo kept"] == "no"
    assert answers(b)["uses 400 MB"] == "yes"
    assert "finds what a long test kept" not in answers(first)

with subtest("a public repo's own jobs run, if only collaborators can open pull requests"):
    done(add("open-mine", event="pull_request"))
    lax = add("open-lax")
    wait_for(control, "ci-control", "octocat/open-lax: no runner, it is public")

with subtest("a repo that the token is not for keeps nobody waiting"):
    other = add("other")
    wait_for(control, "ci-control", "octocat/other: no runner, the token is not for it")

with subtest("outside code gets no runner"):
    outside = [
        add("open-mine", event="pull_request", head="mallory/open-mine"),
        add("open-mine", event="pull_request_target"),
        add("open-mine", event="push", actor="mallory"),
    ]
    for number in outside:
        wait_for(control, "ci-control", f"octocat/open-mine: no runner for job {number}")

with subtest("GitHub gives those to a runner of the repo's own job: it is killed before the first step"):
    own = add("open-mine")
    done(own)
    log = journal()
    for number in outside:
        assert f"job {number}: hook starts" in log, log
        assert f"job {number}: a step runs" not in log and f"job {number}: hook failed" not in log, log
    refused = ci.succeed("journalctl -t ci-runner -o cat")
    for what in ["pull_request by octocat", "pull_request_target by octocat", "push by mallory"]:
        assert f"refused a job of octocat/open-mine: {what}" in refused, refused

with subtest("a deploy leaves a running job alone, the next one has the new config"):
    waiting = add("two", script="wait")
    wait_for(ci, "ci-job-*", f"job {waiting}: a step runs")
    unit = ci.succeed("systemctl list-units --plain --no-legend 'ci-job-*' | awk '{print $1}'").strip()
    pid = ci.get_unit_property(unit, "MainPID")
    listed = json.loads(control.succeed(f"{ssh} ci-control@ci list"))["jobs"]
    assert [(job["repo"], job["busy"], job["memory"] > 0) for job in listed] == [("octocat/two", True, True)], listed
    ci.succeed("/run/current-system/specialisation/changed/bin/switch-to-configuration test")
    assert ci.get_unit_property(unit, "MainPID") == pid
    # Not for a runner: it only ends the wait.
    add("one", script="go", labels=["ubuntu-24.04"])
    done(waiting)
    ci.succeed("systemctl cat ci-job-short@next.service | grep -F hello")

with subtest("a runner whose job was cancelled is taken back"):
    wait_for(control, "ci-control", "is not needed any more")
    assert [runner["repo"] for runner in state()["runners"].values() if runner.get("removed")] == ["octocat/one"]

with subtest("ci-control's key opens nothing else, and works from nowhere else"):
    assert json.loads(control.succeed(f"{ssh} ci-control@ci list"))["kept"] != []
    for command in ["id", "start short x octocat/one", "stop ../../etc", "'list; id'", ""]:
        control.fail(f"{ssh} ci-control@ci {command} < /dev/null")
    # Another address of the same machine.
    control.fail(f"{ssh.replace('-4', '-6')} ci-control@ci list")
    control.fail(f"{ssh} -W 127.0.0.1:8000 ci-control@ci < /dev/null")
    ci.fail("su -s /bin/sh ci-control -c 'systemctl --no-ask-password stop api.service'")

with subtest("asking again for what did not change costs nothing, and refused jobs still wait"):
    now = state()
    assert now["unchanged"] > 0
    assert {job["id"] for job in now["jobs"] if job["status"] == "queued"} >= {lax, other}, now["jobs"]
print(control.succeed("journalctl -u ci-control -o cat --no-pager"))
