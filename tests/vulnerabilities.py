import datetime
import json
import shlex

# tests/vulnerabilities.nix: a collector that scans, and a sender that is the edge too.


def cve(name, criteria, operator="OR", platform=None, **bounds):
    """A CVE as the NVD has it, for one product (vendor:product:version[:update]) and its target software."""
    product, _, target = criteria.partition("/")
    product += "" if product.count(":") == 3 else ":*"
    match = {"vulnerable": True, "criteria": f"cpe:2.3:a:{product}:*:*:*:{target or '*'}:*:*", **bounds}
    nodes = [{"operator": "OR", "cpeMatch": [match]}]
    if platform:
        nodes.append({"operator": "OR", "cpeMatch": [{"vulnerable": False, "criteria": f"cpe:2.3:o:{platform}:-:*:*:*:*:*:*:*"}]})
    return {
        "id": name,
        "metrics": {"cvssMetricV31": [{"cvssData": {"baseScore": 9.8}}]},
        "configurations": [{"operator": operator, "nodes": nodes}],
    }


def publish(cves, exploited, likely):
    """Puts the files where the edge downloads them, and has it do so."""
    today = datetime.date.fromisoformat(sender.succeed("date +%F").strip())
    files = {f"CVE-{today.year - 1}.json": {"cve_items": []}, f"CVE-{today.year}.json": {"cve_count": len(cves), "cve_items": cves}}
    files["kev.json"] = {"vulnerabilities": [{"cveID": name} for name in exploited]}
    sender.succeed("mkdir -p /srv/sources")
    for name, content in files.items():
        sender.succeed(f"printf %s {shlex.quote(json.dumps(content, indent=2))} > /srv/sources/{name}")
    # The kernel's record: fixed in 6.12.88 and in 6.18.29.
    fixes = [{"type": "ECOSYSTEM", "events": [{"introduced": a}, {"fixed": b}]} for a, b in (("6.7.0", "6.12.88"), ("6.13.0", "6.18.29"))]
    kernel = {"id": "CVE-2026-0011", "affected": [{"package": {"name": "Kernel", "ecosystem": "Linux"}, "ranges": fixes}]}
    sender.succeed(f"cd /srv/sources && printf %s {shlex.quote(json.dumps(kernel))} > CVE-2026-0011.json && zip -q kernel.zip CVE-2026-0011.json && rm CVE-2026-0011.json")
    # Yesterday's scores: today's are not out yet.
    scores = "#model_version:v1\ncve,epss,percentile\n" + "".join(f"{name},{score},0.5\n" for name, score in likely.items())
    epss = f"/srv/sources/epss-{today - datetime.timedelta(days=1)}.csv.gz"
    sender.succeed("xz -f /srv/sources/CVE-*.json", f"printf %s {shlex.quote(scores)} | gzip > {epss}")
    sender.succeed("systemctl start vulnerability-data.service")


def messages():
    out = sender.succeed(f"curl -sSf -u '{PHONE}' 'http://127.0.0.1:2586/alerts/json?poll=1&since=all'")
    return [json.loads(line) for line in out.splitlines()]


def scan():
    """Runs the scan, gives its lines and the messages it sent."""
    before = len(messages())
    collector.succeed("systemctl start vulnerability-scan.service")
    lines = collector.succeed("journalctl -o cat -t vulnerability-scan _SYSTEMD_INVOCATION_ID=$(systemctl show -P InvocationID vulnerability-scan.service)")
    return lines, messages()[before:]


def wait_for_log(text, host):
    collector.wait_until_succeeds(
        "curl -sf http://127.0.0.1:9429/select/logsql/query"
        f" --data-urlencode 'query=_HOSTNAME:={host} SYSLOG_IDENTIFIER:=\"package-inventory\" \"{text}\" | limit 1' | grep -q .",
        timeout=180,
    )


start_all()
collector.wait_for_unit("victorialogs.service")
collector.wait_for_open_port(9428)
sender.wait_for_unit("nginx.service")
sender.wait_for_unit("ntfy-sh.service")
sender.wait_for_open_port(2586)

with subtest("the edge downloads the data, and only the collector reads it"):
    publish([cve("CVE-2026-0001", "openssl:openssl:*", versionEndExcluding="99")], ["CVE-2026-0001"], {"CVE-2026-0001": 0.02})
    index = json.loads(collector.succeed("curl -4 -sSf http://sender/vulnerability-data/index.json"))
    assert len(index["nvd"]) == 2, index
    status = sender.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/vulnerability-data/index.json")
    assert status == "403", status

with subtest("a host lists its real packages, one that did not is named"):
    collector.succeed("systemctl start package-inventory.service")
    wait_for_log("packages", "collector")
    collector.wait_until_succeeds(
        "curl -sf http://127.0.0.1:9429/select/logsql/query"
        " --data-urlencode 'query=_HOSTNAME:=sender SYSLOG_IDENTIFIER:=systemd | limit 1' | grep -q .",
        timeout=180,
    )
    lines, sent = scan()
    assert "CVE-2026-0001 openssl" in lines and "not checked: sender" in lines, lines
    assert len(sent) == 1 and sent[0]["priority"] == 4 and sent[0]["title"] == "1 vulnerable package to update", sent
    assert "on collector\nAttackers use it: CVE-2026-0001. New." in sent[0]["message"], sent
    assert "no package list: sender" in sent[0]["message"], sent

with subtest("both hosts have it, the next message does not call it new"):
    sender.succeed("systemctl start package-inventory.service")
    wait_for_log("packages", "sender")
    lines, sent = scan()
    assert "not checked: none" in lines, lines
    assert "on collector, sender\nAttackers use it: CVE-2026-0001.\n" in sent[0]["message"], sent

with subtest("other software of the same name, other platforms, patched and ignored CVEs are left out"):
    # A list of our own in place of the sender's: newer than its real one.
    entries = "git-2.51.0 brotli-1.2.1-lib curl-8.17.0-bin avahi-0.8 avahi!CVE-2026-0004 zlib-1.3.1 openssh-9.9p1 git-minimal-2.51.0"
    sender.succeed(f"logger -t package-inventory 'packages 9999999999 1/1 {entries}'")
    wait_for_log("9999999999", "sender")
    publish(
        [
            cve("CVE-2026-0001", "jenkins:git:*/jenkins", versionEndIncluding="4.11.3"),
            cve("CVE-2026-0002", "andybalholm:brotli:*/go", versionEndExcluding="1.2.7"),
            cve("CVE-2026-0003", "haxx:curl:*", "AND", "microsoft:windows", versionEndExcluding="8.18.0"),
            cve("CVE-2026-0004", "avahi:avahi:0.8"),
            cve("CVE-2026-0005", "zlib:zlib:1.3.1"),
            # Its fixed version, and one that never had it.
            cve("CVE-2026-0006", "openbsd:openssh:*", versionEndExcluding="9.9p1"),
            cve("CVE-2026-0007", "openbsd:openssh:*", versionStartIncluding="9.10", versionEndExcluding="10.0"),
            # Says nothing about versions.
            cve("CVE-2026-0008", "openbsd:openssh:-"),
            # Real, but nobody uses it.
            cve("CVE-2026-0009", "git-scm:git:*", versionEndExcluding="2.51.1"),
        ],
        [f"CVE-2026-000{n}" for n in range(1, 9)],
        {"CVE-2026-0009": 0.01},
    )
    lines, sent = scan()
    found = {line.split()[0] for line in lines.splitlines() if line.startswith("CVE-") and "sender" in line}
    assert found == {"CVE-2026-0009"} and "0 urgent" in lines, lines
    assert sent == [], sent

with subtest("one that is likely to be used soon is urgent"):
    # The NVD puts the p1 in a field of its own.
    publish([cve("CVE-2026-0010", "openbsd:openssh:9.9:p1")], ["CVE-2026-0001"], {"CVE-2026-0010": 0.42})
    lines, sent = scan()
    assert "openssh 9.9p1 on sender\n42% chance of attacks within 30 days: CVE-2026-0010. New." in sent[0]["message"], (lines, sent)

with subtest("a kernel is only named when its own branch lacks the fix"):
    sender.succeed("logger -t package-inventory 'packages 99999999999 1/1 linux-6.12.123 linux-6.18.20-modules'")
    wait_for_log("linux-6.12.123", "sender")
    everything = cve("CVE-2026-0011", "linux:linux_kernel:*", versionStartIncluding="5.3", versionEndExcluding="6.18.29")
    publish([everything], ["CVE-2026-0011"], {})
    lines, sent = scan()
    assert "linux 6.18.20 on sender\nAttackers use it: CVE-2026-0011. New." in sent[0]["message"] and "6.12.123" not in lines, (lines, sent)

with subtest("a download that fails keeps the old data"):
    sender.succeed("rm /srv/sources/kev.json")
    sender.fail("systemctl start vulnerability-data.service")
    collector.succeed("curl -4 -sSf http://sender/vulnerability-data/kev.json")
