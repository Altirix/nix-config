runners = ["github-runner-one", "github-runner-two", "github-runner-open"]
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


def journal(unit):
    return machine.succeed(f"journalctl -u {unit} -o cat --no-pager")


machine.wait_for_unit("multi-user.target")
machine.wait_for_open_port(8000)

with subtest("no runner starts without the token"):
    for unit in runners:
        assert machine.get_unit_property(unit, "ConditionResult") == "no", unit

# As README.md, Set up, says.
machine.succeed("printf github_pat_test | install -m 600 /dev/stdin /var/lib/ci-runner/token")
machine.succeed("systemctl start --no-block " + " ".join(runners))

with subtest("a runner takes one job after the other"):
    for unit in runners[:2]:
        machine.wait_until_succeeds(f"test $(journalctl -u {unit} -o cat | grep -c '^job: done') -ge 2", timeout=600)

with subtest("it registers for one job, under the host's name"):
    log = journal("github-runner-one")
    print(log)
    assert log.count("registered: ") >= 2
    for arg in ["--ephemeral", "--replace", "--url https://github.com/octocat/one", "--name ci-one", "--labels lab"]:
        assert arg in log, arg

with subtest("what a job can and can't reach"):
    for unit in runners[:2]:
        lines = journal(unit).splitlines()
        for what, answer in expected.items():
            answers = {line.rsplit(": ", 1)[1] for line in lines if line.startswith(f"job: {what}: ")}
            assert answers == {answer}, f"{unit}: {what}: {answers}"

with subtest("the private address does answer outside a job"):
    machine.succeed("curl -s --max-time 5 http://10.99.0.1:8000/")

with subtest("a public repo gets no runner"):
    machine.wait_until_succeeds("journalctl -u github-runner-open -o cat | grep -F 'octocat/open is not private'")
    assert "registered: " not in journal("github-runner-open")
