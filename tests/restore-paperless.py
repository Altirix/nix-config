# Paperless for tests/restore.nix: a user, and a scanned document that OCR made searchable.
import json

API = "http://localhost:8000/api"
AUTH = "-u alice:restore-test"


def ready(host):
    for unit in ("scheduler", "task-queue", "consumer", "web"):
        host.wait_for_unit(f"paperless-{unit}.service", timeout=1800)
    # nginx answers 502 until the web server listens.
    host.wait_until_succeeds(f"curl -sS -o /dev/null -w '%{{http_code}}' {API}/ | grep -qv ^5", timeout=900)


def found(host, word):
    return json.loads(host.succeed(f"curl -fsS {AUTH} '{API}/documents/?query={word}'"))["results"]


def add(host, word):
    host.succeed(
        f"magick -size 600x80 xc:white -font {FONT} -pointsize 32 -fill black -annotate +10+50 'invoice {word}' /tmp/{word}.png",
        f"curl -fsS {AUTH} -F document=@/tmp/{word}.png {API}/documents/post_document/",
    )
    host.wait_until_succeeds(f"curl -fsS {AUTH} '{API}/documents/?query={word}' | grep -q '\"count\":1'", timeout=900)


def checksums(host, document):
    """Of the original, and of the PDF that Paperless made of it."""
    url = f"{API}/documents/{document}/download/"
    return [host.succeed(f"curl -fsS {AUTH} '{url}{query}' | sha256sum").split()[0] for query in ("?original=true", "")]


def fill(host):
    host.succeed("DJANGO_SUPERUSER_PASSWORD=restore-test paperless-manage createsuperuser --noinput --username alice --email alice@example.com")
    add(host, "walrus")
    document = found(host, "walrus")[0]["id"]
    kept = checksums(host, document)
    assert kept[0] != kept[1], kept
    return document, kept


def is_fresh(host, kept):
    host.fail(f"curl -fsS {AUTH} {API}/documents/")


def restore(host):
    units = "paperless-web paperless-task-queue paperless-scheduler paperless-consumer"
    host.succeed(
        f"systemctl stop paperless-mcp-user.timer {units}",
        "restic-offsite restore latest --target /",
        "sudo -u postgres dropdb paperless",
        "sudo -u postgres psql -v ON_ERROR_STOP=1 -d postgres -f /var/backup/postgresql/paperless.sql",
        f"systemctl start {units} paperless-mcp-user.timer",
    )


def check(host, kept):
    document, sums = kept
    assert [d["id"] for d in found(host, "walrus")] == [document]
    assert checksums(host, document) == sums
    # It still takes a new one.
    if not found(host, "heron"):
        add(host, "heron")
