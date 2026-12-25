units = {
    private: ["one", "two", "wrong"],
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
        f"test $(journalctl -u github-runner-{name} -o cat | grep -cF '{line}') -ge {count}", timeout=600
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

own = [(private, "one"), (private, "two"), (public, "mine-1"), (public, "mine-2")]

with subtest("a runner takes one job after the other"):
    for machine, name in own:
        wait_for_line(machine, name, "job: done", 2)

with subtest("it registers for one job, under the host's name"):
    log = journal(private, "one")
    print(log)
    assert log.count("registered: ") >= 2
    for arg in ["--ephemeral", "--replace", "--url https://github.com/octocat/one", "--name private-one", "--labels lab"]:
        assert arg in log, arg

with subtest("what a job can and can't reach"):
    for machine, name in own:
        lines = journal(machine, name).splitlines()
        for what, answer in expected.items():
            answers = {line.rsplit(": ", 1)[1] for line in lines if line.startswith(f"job: {what}: ")}
            assert answers == {answer}, f"{name}: {what}: {answers}"

with subtest("a job has the memory limit of its repo, and only that one"):
    assert private.get_unit_property("github-runner-one", "MemoryMax") == str(1024**3)
    assert private.get_unit_property("github-runner-one", "OOMPolicy") == "continue"
    assert private.get_unit_property("github-runner-two", "MemoryMax") == "infinity"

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
