# The test script of vaultwarden.nix, which puts `site` in front.
import json
import shlex

EMAIL = "ana@example.com"
# What an app sends: a hash of the master password, and keys and names it encrypted.
HASH = "bWFkZSB1cCBtYXN0ZXIgcGFzc3dvcmQgaGFzaA=="
CIPHERTEXT = "2.AAAAAAAAAAAAAAAAAAAAAA==|AAAAAAAAAAAAAAAAAAAAAA==|AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="


def request(path, body=None, token=None, form=None):
    """The status and the body of a request from the device."""
    cmd = ["curl", "-sk", "-w", "\n%{http_code}", f"https://{site}{path}"]
    cmd += ["-H", "Accept: application/json", "-H", "Device-Type: 9"]
    # Vaultwarden refuses an app that doesn't say its version.
    cmd += ["-H", "Bitwarden-Client-Version: 2026.11.0"]
    if token:
        cmd += ["-H", f"Authorization: Bearer {token}"]
    if form:
        for key, value in form.items():
            cmd += ["--data-urlencode", f"{key}={value}"]
    elif body is not None:
        cmd += ["-H", "Content-Type: application/json", "-d", json.dumps(body)]
    answer, status = device.succeed(shlex.join(cmd)).rsplit("\n", 1)
    return int(status), answer


def ok(result):
    status, answer = result
    assert status == 200, f"{status}: {answer}"
    return json.loads(answer)


def ask_to_register():
    return request(
        "/identity/accounts/register/send-verification-email",
        {"email": EMAIL, "name": "Ana"},
    )


def sign_in(master_hash=HASH):
    return request(
        "/identity/connect/token",
        form={
            "grant_type": "password",
            "username": EMAIL,
            "password": master_hash,
            "scope": "api offline_access",
            "client_id": "web",
            "device_identifier": "00000000-0000-4000-8000-000000000001",
            "device_name": "test",
            "device_type": "9",
        },
    )


def names(token):
    return [c["name"] for c in ok(request("/api/sync", token=token))["ciphers"]]


start_all()
vault.wait_for_unit("vaultwarden.service")
vault.wait_for_open_port(8000)
edge.wait_for_unit("nginx.service")
edge.wait_for_open_port(443)
device.wait_for_unit("multi-user.target")

with subtest("the web vault comes through the edge"):
    page = device.succeed(f"curl -skf https://{site}/")
    assert "Vaultwarden" in page, page

with subtest("only the edge reaches the port"):
    edge.succeed("curl -sf http://vault:8000/alive")
    device.fail("curl -s -m 5 http://vault:8000/alive")

with subtest("no admin page"):
    # Vaultwarden answers with a page that says it is off, and takes no token.
    _, answer = request("/admin")
    assert "disabled" in answer, answer

with subtest("no account without an invitation"):
    status, answer = ask_to_register()
    assert status == 400 and "not allowed" in answer, f"{status}: {answer}"
    vault.fail("vaultwarden-invite \"x'); DROP TABLE users; --@example.com\"")
    # Upper case, as someone may type it.
    vault.succeed("vaultwarden-invite Ana@Example.com")

with subtest("an invited person makes an account and signs in"):
    verification = ok(ask_to_register())
    ok(
        request(
            "/identity/accounts/register/finish",
            {
                "email": EMAIL,
                "emailVerificationToken": verification,
                "masterPasswordHash": HASH,
                "kdf": 0,
                "kdfIterations": 600000,
                "userSymmetricKey": CIPHERTEXT,
                "userAsymmetricKeys": {
                    "publicKey": "AAAA",
                    "encryptedPrivateKey": CIPHERTEXT,
                },
            },
        )
    )
    status, answer = sign_in("d3Jvbmc=")
    assert status == 400, f"{status}: {answer}"
    token = ok(sign_in())["access_token"]

with subtest("the invitation was good for one account"):
    status, answer = ask_to_register()
    assert status == 400, f"{status}: {answer}"

with subtest("the client's own address reaches Vaultwarden"):
    address = vault.succeed("getent ahostsv4 device | awk 'NR==1 {print $1}'").strip()
    vault.succeed(f"journalctl -u vaultwarden.service | grep -F 'IP: {address}'")

with subtest("an item is saved and synced"):
    ok(
        request(
            "/api/ciphers",
            {
                "type": 1,
                "name": CIPHERTEXT,
                "login": {"username": CIPHERTEXT, "password": CIPHERTEXT},
            },
            token=token,
        )
    )
    assert names(token) == [CIPHERTEXT]

with subtest("the vault is lost and restored as the README says"):
    vault.succeed("systemctl start restic-backups-offsite.service")
    vault.succeed("systemctl stop vaultwarden.service")
    vault.succeed("find /var/lib/vaultwarden /var/backup/sqlite -mindepth 1 -delete")

    vault.succeed("restic-offsite restore latest --target /")
    # As on a fresh install, where the service's user can have another id than the files.
    vault.succeed("chown -R 12345:12345 /var/lib/vaultwarden")
    vault.succeed(
        "rm -f /var/lib/vaultwarden/db.sqlite3-wal /var/lib/vaultwarden/db.sqlite3-shm"
    )
    vault.succeed(
        "install -m 600"
        " /var/backup/sqlite/var/lib/vaultwarden/db.sqlite3 /var/lib/vaultwarden/db.sqlite3"
    )
    vault.succeed("chown -R vaultwarden:vaultwarden /var/lib/vaultwarden")
    vault.succeed("systemctl start vaultwarden.service")
    vault.wait_for_open_port(8000)

    # The session from before still counts: its signing key came back too.
    assert names(token) == [CIPHERTEXT]
    ok(sign_in())
