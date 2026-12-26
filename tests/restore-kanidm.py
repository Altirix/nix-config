# Kanidm for tests/restore.nix: what provisioning does not make again on a fresh host, a person's password and id.
import json
import re
import shlex

URL = "https://auth.test:8443"
PASSWORD = "a long passphrase for the test"  # noqa: S105


def ready(host):
    host.wait_for_unit("kanidm.service", timeout=900)
    host.wait_for_open_port(8443)


def kanidm(host, command, env=""):
    return host.succeed(f"KANIDM_URL=https://localhost:8443 KANIDM_NAME=idm_admin KANIDM_ACCEPT_INVALID_CERTS=true {env} kanidm {command}")


def person_id(host):
    """Alice's id, which her tokens carry as `sub`: apps know her by it."""
    kanidm(host, "login", "KANIDM_PASSWORD=$(cat /run/secrets/kanidm-idm-admin-password)")
    return re.findall(r"uuid: (\S+)", kanidm(host, "person get alice"))[0]


def signs_in(host):
    end = json.loads(host.succeed(shlex.join(["sso-browser", "open", f"{URL}/ui/apps", "alice", PASSWORD])))
    print(end["url"], end["status"], end["pages"])
    return end["url"] == f"{URL}/ui/apps" and end["status"] == 200


def newest(host):
    return host.succeed("ls /var/lib/kanidm/backups | tail -1").strip()


def fill(host):
    kept = person_id(host)
    # A password alone: the default wants a second factor with it.
    kanidm(host, "group account-policy credential-type-minimum idm_all_persons any")
    token = re.findall(r"/ui/reset\?token=(\S+)", kanidm(host, "person credential create-reset-token alice"))[0]
    host.succeed(shlex.join(["sso-browser", "enrol", f"{URL}/ui/reset?token={token}", PASSWORD]))
    assert signs_in(host)
    # Two more online backups: the first may have started before the password was set.
    for _ in range(2):
        last = newest(host)
        host.wait_until_succeeds(f"test \"$(ls /var/lib/kanidm/backups | tail -1)\" != '{last}'", timeout=180)
    return kept


def is_fresh(host, kept):
    assert person_id(host) != kept
    assert not signs_in(host)


def restore(host):
    host.succeed(
        "systemctl stop kanidm",
        "restic-offsite restore latest --target /",
        # Restored with the lost machine's ids, or the next line would prove nothing.
        "test $(stat -c %u /var/lib/kanidm/backups) != $(id -u kanidm)",
        "chown -R kanidm:kanidm /var/lib/kanidm",
    )
    print(host.succeed("ls -l /var/lib/kanidm/backups"))
    host.succeed(
        f"sudo -u kanidm kanidmd database restore -c /etc/kanidm/server.toml /var/lib/kanidm/backups/{newest(host)}",
        "systemctl start kanidm",
    )


def check(host, kept):
    assert signs_in(host)
    assert person_id(host) == kept
