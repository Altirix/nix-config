# The rest of the script of tests/immich.nix, which sets `photo` first.
import base64
import hashlib
import json
import re
import shlex
from urllib.parse import urlsplit

PASSWORD = "a long passphrase for the test"  # noqa: S105
VERIFIER = "immich-test-verifier-" + "0" * 32
CALLBACK = "app.immich:///oauth-callback"
MEDIA = "/srv/photos"


def kanidm(command, env=""):
    """One command of idm_admin's on the server, over loopback as provisioning does."""
    return auth.succeed(f"KANIDM_URL=https://localhost:8443 KANIDM_NAME=idm_admin KANIDM_ACCEPT_INVALID_CERTS=true {env} kanidm {command}")


def api(path, body=None, token=None, method=None, args=""):
    """Immich's status and answer, through the edge."""
    command = ["curl", "-ksS", "-w", "\n%{http_code}"]
    if token:
        command += ["-H", f"Authorization: Bearer {token}"]
    if body is not None:
        command += ["--json", json.dumps(body)]
    if method:
        command += ["-X", method]
    answer, _, status = client.succeed(f"{shlex.join(command)} {args} https://photos.test/api{path}").rpartition("\n")
    return int(status), json.loads(answer) if answer.startswith(("{", "[")) else answer


def sign_in(name):
    """As the phone app does it: where the browser ends, and Immich's answer to the code it brought."""
    challenge = base64.urlsafe_b64encode(hashlib.sha256(VERIFIER.encode()).digest()).decode().rstrip("=")
    status, start = api("/oauth/authorize", {"redirectUri": CALLBACK, "state": "s", "codeChallenge": challenge})
    assert status in (200, 201), start
    end = json.loads(client.succeed(shlex.join(["sso-browser", "open", start["url"], name, PASSWORD])))
    if not end["url"].startswith("app.immich:"):
        return end, None
    status, answer = api("/oauth/callback", {"url": end["url"], "state": "s", "codeVerifier": VERIFIER})
    assert status == 201, answer
    return end, answer


start_all()
auth.wait_for_unit("kanidm.service")
auth.wait_for_open_port(8443)
edge.wait_for_unit("nginx.service")
immich.wait_for_unit("postgresql.target", timeout=900)

with subtest("without its mount Immich waits and writes nothing"):
    immich.succeed("systemctl show -P ActiveState immich-media.service | grep -qx activating")
    immich.fail("systemctl is-active immich-server.service")
    immich.fail(f"test -e {MEDIA}/upload")

with subtest("the mount comes and Immich starts on it"):
    immich.succeed("mkfs.ext4 -q /dev/vdb", f"mkdir -p {MEDIA}", f"mount /dev/vdb {MEDIA}")
    immich.wait_for_unit("immich-server.service")
    immich.wait_for_open_port(2283, timeout=900)
    immich.succeed(f"stat -c '%u %g %a' {MEDIA} | grep -qx '350 350 700'")

with subtest("people set a password"):
    kanidm("login", "KANIDM_PASSWORD=$(cat /run/secrets/kanidm-idm-admin-password)")
    # A password alone: the default wants a second factor with it.
    kanidm("group account-policy credential-type-minimum idm_all_persons any")
    for name in ("alice", "bob", "carol"):
        link = re.findall(r"/ui/reset\?token=(\S+)", kanidm(f"person credential create-reset-token {name}"))[0]
        client.succeed(shlex.join(["sso-browser", "enrol", f"https://auth.test/ui/reset?token={link}", PASSWORD]))

with subtest("a stranger can't make themselves the admin of a new Immich, load a database, or use a password"):
    account = {"email": "eve@photos.test", "password": "eve", "name": "Eve"}
    for path, body in {"/auth/admin-sign-up": account, "/admin/database-backups/start-restore": None, "/auth/login": account}.items():
        status, answer = api(path, body, method="POST")
        assert status in (400, 401, 403), (path, status, answer)
    assert api("/server/config")[1]["isInitialized"]

with subtest("the groups in Kanidm say who gets in, and who is the admin"):
    end, alice = sign_in("alice")
    # No consent page.
    assert end["pages"] == ["/ui/login/begin", "/ui/login/pw"], end
    assert alice["isAdmin"] and alice["userEmail"] == "alice@auth.test" and alice["name"] == "Alice", alice
    _, bob = sign_in("bob")
    assert not bob["isAdmin"], bob
    end, nobody = sign_in("carol")
    assert nobody is None and urlsplit(end["url"]).hostname == "auth.test" and "Access Denied" in end["body"], end

token = alice["accessToken"]

with subtest("a photo goes through the edge onto the mount, by person and date"):
    client.succeed(f"cp {photo} /tmp/beach.jpg")
    form = "-F assetData=@/tmp/beach.jpg -F fileCreatedAt=2026-07-04T12:00:00Z -F fileModifiedAt=2026-07-04T12:00:00Z"
    status, asset = api("/assets", token=token, args=form)
    assert status == 201, asset
    stored = f"{MEDIA}/library/alice/2026/2026-07-04/beach.jpg"
    immich.wait_until_succeeds(f"cmp {photo} {stored}", timeout=300)
    client.wait_until_succeeds(f"curl -ksSf -o /dev/null -H 'Authorization: Bearer {token}' https://photos.test/api/assets/{asset['id']}/thumbnail", timeout=300)
    assert api(f"/assets/{asset['id']}", token=bob["accessToken"])[0] in (400, 403, 404)

with subtest("Immich sees the client's address, and only the edge can name it"):
    address = client.succeed("ip -4 -o addr show eth1 | grep -oP 'inet \\K[0-9.]+' | head -1").strip()
    access_log = "/var/log/nginx/access.log"
    immich.succeed(f"grep -q '^{address} ' {access_log}")
    client.succeed("curl -sS -H 'X-Forwarded-For: 192.0.2.7' http://immich/api/server/ping | grep -q pong")
    immich.fail(f"grep -q '^192.0.2.7 ' {access_log}")

with subtest("the database comes back from the dump beside the photos"):
    status, answer = api("/jobs", {"name": "backup-database"}, token=token)
    assert status in (200, 201, 204), answer
    immich.wait_until_succeeds(f"ls {MEDIA}/backups/*.sql.gz", timeout=300)
    immich.succeed("systemctl stop immich-server.service", "sudo -u postgres dropdb immich")
    # The README's commands, Restoring.
    immich.succeed(
        "systemctl restart postgresql-setup.service",
        f"""
        dump=$(ls -t {MEDIA}/backups/*.sql.gz | head -1)
        gunzip -c "$dump" \
          | sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/" \
          | sudo -u postgres psql -d immich --single-transaction -v ON_ERROR_STOP=1 >&2
        """,
        "systemctl start immich-server.service",
    )
    immich.wait_for_open_port(2283, timeout=900)
    # The session is in the database too.
    client.wait_until_succeeds(f"curl -ksSf -H 'Authorization: Bearer {token}' https://photos.test/api/assets/{asset['id']} | grep -q beach.jpg", timeout=120)

with subtest("people keep their library when Kanidm gives them a new id"):
    immich.succeed("""sudo -u postgres psql -d immich -c "UPDATE \\"user\\" SET \\"oauthId\\" = 'before'" """)
    # The README's command.
    immich.succeed("""sudo -u postgres psql -d immich -c "UPDATE \\"user\\" SET \\"oauthId\\" = NULL" """)
    assert sign_in("bob")[1]["userId"] == bob["userId"]

with subtest("without the mount Immich does not start again"):
    immich.succeed("systemctl stop immich-server.service", f"umount {MEDIA}")
    immich.fail("systemctl start immich-server.service")
    immich.fail(f"test -e {MEDIA}/upload")
