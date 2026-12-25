# ruff: noqa: F821 (the driver defines `machine` and `subtest`)

MIRROR = "/srv/github-mirror"


def push(script):
    """Changes a repo on the stand-in for GitHub, from the clone /root/<repo>."""
    machine.succeed("set -eu; export GIT_AUTHOR_NAME=o GIT_AUTHOR_EMAIL=o@example.com GIT_COMMITTER_NAME=o GIT_COMMITTER_EMAIL=o@example.com\n" + script)


def new_repo(name):
    push(f"""
      git init -q --bare -b main /srv/github/octocat/{name}.git
      git clone -q /srv/github/octocat/{name}.git /root/{name} 2>/dev/null
      cd /root/{name}
      git checkout -q -B main
      echo first > file && git add file && git commit -qm first && git push -q origin main
    """)


def git(repo, command):
    """As admin, who reads the copies."""
    return machine.succeed(f"sudo -u admin git -C {MIRROR}/{repo}.git {command}").strip()


def github(repo, command):
    return machine.succeed(f"git -C /srv/github/octocat/{repo}.git {command}").strip()


def refs(repo, *where):
    return git(repo, "for-each-ref --format='%(objectname) %(refname)' " + " ".join(where)).splitlines()


def run():
    machine.succeed("systemctl start github-mirror")


machine.wait_for_unit("multi-user.target")
machine.wait_for_open_port(8000)
for repo in ["one", "two"]:
    new_repo(repo)
push("""
  cd /root/one
  git tag v1 && git tag -a -m note v2
  git branch feature && git branch merged
  git push -q origin --all && git push -q origin --tags
""")

with subtest("nothing is copied without the share, or without the token"):
    machine.succeed("install -m 600 <(printf github_pat_test) /var/lib/github-mirror/token")
    machine.fail("systemctl start github-mirror")
    machine.succeed(f"test ! -e {MIRROR}")
    machine.succeed(f"mkdir -p {MIRROR} && mount -t tmpfs none {MIRROR}")
    machine.succeed("mv /var/lib/github-mirror/token /root/token")
    machine.fail("systemctl start github-mirror")
    assert machine.get_unit_property("github-mirror", "ActiveState") == "failed"
    machine.succeed("mv /root/token /var/lib/github-mirror/token")

with subtest("every repo is copied, from every page"):
    run()
    for repo in ["one", "two"]:
        assert refs(repo, "refs/heads", "refs/tags") == github(repo, "for-each-ref --format='%(objectname) %(refname)'").splitlines()
    assert git("one", "symbolic-ref HEAD") == "refs/heads/main"

with subtest("the token is in no file of the copies, and others can't read them"):
    machine.fail(f"grep -r github_pat {MIRROR}")
    machine.fail(f"sudo -u nobody ls {MIRROR}")

with subtest("new commits come, and leave nothing in refs/old"):
    push("cd /root/one && echo second > file && git commit -qam second && git push -q origin main")
    run()
    assert git("one", "rev-parse main") == github("one", "rev-parse main")
    assert refs("one", "refs/old") == []

with subtest("what a force push, a deleted branch and a moved tag had stays"):
    main, feature, tag = (git("one", f"rev-parse {ref}") for ref in ["main", "feature", "v2"])
    # feature/next can't be there next to feature.
    push("""
      cd /root/one
      git commit -q --amend -m rewritten && git push -q --force origin main
      git push -q origin :feature && git branch -D feature
      git branch feature/next && git push -q origin feature/next
      git tag -f -a -m again v2 v1 && git push -q --force origin v2
    """)
    # GitHub drops what no branch has.
    github("one", "reflog expire --expire=now --all")
    github("one", "gc -q --prune=now")
    machine.fail(f"git -C /srv/github/octocat/one.git cat-file -e {main}")
    run()
    assert refs("one", "refs/heads", "refs/tags") == github("one", "for-each-ref --format='%(objectname) %(refname)'").splitlines()
    kept = {ref.split("/", 3)[3]: sha for sha, ref in (line.split() for line in refs("one", "refs/old"))}
    assert kept == {"heads/main": main, "heads/feature": feature, "tags/v2": tag}, kept
    machine.succeed(f"sudo -u github-mirror git -C {MIRROR}/one.git gc -q --prune=now")
    assert git("one", f"show {main}:file") == "second"

with subtest("the next run keeps nothing twice"):
    run()
    assert len(refs("one", "refs/old")) == 3

with subtest("a copy clones and goes back to a new server, without the kept refs"):
    machine.succeed("sudo -u admin git init -q --bare -b main /tmp/new.git")
    machine.succeed(f"sudo -u admin git clone -q --mirror {MIRROR}/one.git /tmp/clone")
    machine.succeed("cd /tmp/clone && sudo -u admin git push -q /tmp/new.git 'refs/heads/*:refs/heads/*' 'refs/tags/*:refs/tags/*'")
    new = machine.succeed("sudo -u admin git -C /tmp/new.git for-each-ref --format='%(objectname) %(refname)'").splitlines()
    assert new == refs("one", "refs/heads", "refs/tags"), new

with subtest("a repo that is emptied, and one that is deleted, stay"):
    two = git("two", "rev-parse main")
    machine.succeed("rm -r /srv/github/octocat/two.git /root/two /root/one")
    machine.succeed("rm -r /srv/github/octocat/one.git && git init -q --bare -b main /srv/github/octocat/one.git")
    last = git("one", "rev-parse main")
    run()
    assert git("two", "rev-parse main") == two
    assert f"{last} refs/old/" in "\n".join(refs("one", "refs/old"))
    machine.succeed("journalctl -u github-mirror -o cat | grep -F 'two.git: not on GitHub'")

with subtest("one repo that fails does not stop the others, and is a failed run"):
    machine.succeed("mkdir /srv/github/octocat/broken.git")
    new_repo("three")
    machine.fail("systemctl start github-mirror")
    git("three", "rev-parse main")
    machine.succeed("rm -r /srv/github/octocat/broken.git")

with subtest("a list that GitHub refuses or that is empty is a failed run, and the copies stay"):
    machine.succeed("rm -r /srv/github/octocat/*")
    machine.fail("systemctl start github-mirror")
    machine.succeed("printf expired > /var/lib/github-mirror/token")
    machine.fail("systemctl start github-mirror")
    git("three", "rev-parse main")
