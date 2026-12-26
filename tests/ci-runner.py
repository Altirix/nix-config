import re

units = {
    private: ["one", "one-long", "two", "wrong", "idle", "slow"],
    public: ["mine-1", "mine-2", "fork", "target", "lax", "wrong"],
}
expected = {
    "finds a file of the last job": "no",
    "finds a temporary file of the last job": "no",
    "finds a process of the last job": "no",
    "reads the token": "no",
    "reads the runner's copy of the token": "no",
    "lists the other repo's files": "no",
    "is root through sudo": "no",
    "reaches loopback": "yes",
    "reaches a private address": "no",
    "adds to the nix store": "yes",
}


def journal(machine, name):
    return machine.succeed(f"journalctl -u github-runner-{name} -o cat --no-pager")


def wait_for_line(machine, name, line, count=1):
    machine.wait_until_succeeds(
        f"test $(journalctl -u github-runner-{name} -o cat | grep -cF -e '{line}') -ge {count}", timeout=600
    )


start_all()
for machine, names in units.items():
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_open_port(8000)
    with subtest("no runner starts without the token"):
        for name in names:
            assert machine.get_unit_property(f"github-runner-{name}", "ConditionResult") == "no", name

# As README.md, Set up, says.
for machine, names in units.items():
    machine.succeed("printf github_pat_test | install -m 600 /dev/stdin /var/lib/ci-runner/token")
    machine.succeed("systemctl start --no-block " + " ".join(f"github-runner-{name}" for name in names))

own = [(private, "one"), (private, "one-long"), (private, "two"), (public, "mine-1"), (public, "mine-2")]

with subtest("a runner takes one job after the other"):
    for machine, name in own:
        wait_for_line(machine, name, "job: done", 2)

with subtest("it registers for one job, under the host's name"):
    log = journal(private, "one")
    print(log)
    assert log.count("registered: ") >= 2
    for arg in ["--ephemeral", "--replace", "--url https://github.com/octocat/one", "--name private-one", "--labels lab "]:
        assert arg in log, arg
    log = journal(private, "one-long")
    assert "--labels lab-long " in log and "--name private-one-long " in log, log

with subtest("what a job can and can't reach"):
    for machine, name in own:
        lines = journal(machine, name).splitlines()
        for what, answer in expected.items():
            answers = {line.rsplit(": ", 1)[1] for line in lines if line.startswith(f"job: {what}: ")}
            assert answers == {answer}, f"{name}: {what}: {answers}"

with subtest("each job has its own limits, and all of them one together"):
    for name, memory, weight in [("one", 300 * 1024**2, 100), ("one-long", 1024**3, 20), ("two", "infinity", 100)]:
        unit = f"github-runner-{name}"
        assert private.get_unit_property(unit, "MemoryMax") == str(memory), name
        assert private.get_unit_property(unit, "CPUWeight") == str(weight), name
        assert private.get_unit_property(unit, "Slice") == "runners.slice", name
    assert private.get_unit_property("runners.slice", "MemoryMax") == str(1536 * 1024**2)

with subtest("a long test finds what the last one kept, a short one has no such folder"):
    answers = re.findall("job: finds what a long test kept: (.*)", journal(private, "one-long"))
    assert answers[0] == "no" and set(answers[1:]) == {"yes"}, answers
    assert "a long test kept" not in journal(private, "one")

with subtest("a job over its limit loses the process that wants too much, and goes on"):
    answers = set(re.findall("job: uses 400 MB: (.*)", journal(private, "one")))
    assert answers == {"no"}, answers
    answers = set(re.findall("job: uses 400 MB: (.*)", journal(private, "one-long")))
    assert answers == {"yes"}, answers

with subtest("the private address does answer outside a job"):
    private.succeed("curl -s --max-time 5 http://10.99.0.1:8000/")

with subtest("no step of a fork's job runs, and the runner comes back"):
    for name in ["fork", "target"]:
        wait_for_line(public, name, "job: hook starts", 2)
        log = journal(public, name)
        assert "job: a step runs" not in log, log
        assert "job: hook failed" not in log, log
    public.succeed("journalctl -t ci-runner -o cat | grep -F 'refused a job of octocat/open-fork: pull_request,'")
    public.succeed("journalctl -t ci-runner -o cat | grep -F 'refused a job of octocat/open-target: pull_request_target,'")

with subtest("a repo of the wrong kind, or open to outsiders, gets no runner"):
    for machine, name, why in [
        (private, "wrong", "octocat/open-mine is not private"),
        (public, "wrong", "octocat/one is not public"),
        (public, "lax", "without approval (first_time_contributors)"),
    ]:
        wait_for_line(machine, name, why)
        assert "registered: " not in journal(machine, name), name

with subtest("a switch leaves a running job alone, and an idle runner changes at once"):
    wait_for_line(private, "idle", "registered: ")
    private.succeed("touch /run/start-slow-job")
    # The whole command line, else it finds the builder's shell too.
    build = "-xf '/nix/store/[^ ]*/bin/sleep 3600'"
    private.wait_until_succeeds(f"pgrep {build}", timeout=300)

    def main_pid(unit):
        return private.get_unit_property(unit, "MainPID")

    before = {unit: main_pid(unit) for unit in ["github-runner-slow", "nix-daemon"]}
    print(private.succeed("/run/current-system/specialisation/next/bin/switch-to-configuration test 2>&1"))

    wait_for_line(private, "idle", "--labels lab,next ")
    private.succeed("journalctl -u ci-runner-refresh -o cat | grep -F 'slow has a job'")
    # The daemon is a new one, and what it built for the job goes on.
    assert main_pid("nix-daemon") != before["nix-daemon"]
    private.succeed(f"pkill {build}")
    wait_for_line(private, "slow", "slow job: build done")
    assert main_pid("github-runner-slow") == before["github-runner-slow"]
    # README.md, Deploy while jobs run: a limit applies at once.
    limit = private.succeed("cat /sys/fs/cgroup/runners.slice/github-runner-slow.service/memory.max").strip()
    assert limit == str(500 * 1024**2), limit
    assert "--labels lab,next " not in journal(private, "slow")

with subtest("the busy runner changes when its job ends"):
    private.succeed("touch /run/finish-slow-job")
    wait_for_line(private, "slow", "--labels lab,next ")
    log = journal(private, "slow")
    assert log.index("slow job: done") < log.index("--labels lab,next "), log
