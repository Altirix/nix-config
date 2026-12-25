# Balance for tests/restore.nix: a group opened with its link, and a receipt in it.
import hashlib
import re

SITE = "http://balance.test"
RECEIPT = "%PDF-1.4\n% receipt\n%%EOF\n"
SHA256 = hashlib.sha256(RECEIPT.encode()).hexdigest()


def ready(host):
    host.wait_for_unit("balance-worker.service", timeout=1800)
    host.wait_for_unit("caddy.service", timeout=1800)
    host.wait_until_succeeds(f"curl -fsS {SITE}/v1/healthz", timeout=300)


def receipt(group, number):
    return f"{SITE}/v1/groups/{group}/attachments/01900000-0000-7000-8000-{number:012}"


def upload(host, token, group, number):
    host.succeed(
        f"printf '{RECEIPT.replace('%', '%%')}' > /tmp/receipt.pdf",
        f"curl -fsS -X PUT -H 'Authorization: Bearer {token}' -H 'Content-Type: application/pdf' "
        f"-H 'X-Attachment-Sha256: {SHA256}' --data-binary @/tmp/receipt.pdf {receipt(group, number)}",
    )


def fill(host):
    out = host.succeed("balance-admin groups create --name Flat --currency GBP --member Ana --member Ben")
    token, group = re.findall(r"/g#t=([^&\s]+)&g=([0-9a-f-]+)", out)[0]
    upload(host, token, group, 1)
    return token, group


def is_fresh(host, kept):
    token, group = kept
    code = host.succeed(f"curl -sS -o /dev/null -w '%{{http_code}}' -H 'Authorization: Bearer {token}' {SITE}/v1/groups/{group}")
    assert code == "401", code


def restore(host):
    host.succeed(
        "systemctl stop balance-api balance-worker balance-migrate",
        "restic-offsite restore latest --target /",
        # Restored with the lost machine's ids, or the next line would prove nothing.
        "test $(stat -c %u /var/lib/balance/files) != $(id -u balance)",
        "chown -R balance:balance /var/lib/balance",
        "sudo -u postgres dropdb balance",
        "sudo -u postgres psql -v ON_ERROR_STOP=1 -d postgres -f /var/backup/postgresql/balance.sql",
        "systemctl start balance-api balance-worker",
    )


def check(host, kept):
    token, group = kept
    member = f"curl -fsS -H 'Authorization: Bearer {token}'"
    # The old link opens the group.
    assert '"Flat"' in host.succeed(f"{member} {SITE}/v1/groups/{group}")
    sha256 = host.succeed(f"{member} {receipt(group, 1)} | sha256sum").split()[0]
    assert sha256 == SHA256, sha256
    # The API can write next to the restored files.
    upload(host, token, group, 2)
