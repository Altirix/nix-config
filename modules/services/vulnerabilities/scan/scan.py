"""The weekly vulnerability scan on the monitoring VM (../README.md).

Reads each host's package list from VictoriaLogs and the public data from the edge, prints every finding (the journal,
which goes to VictoriaLogs) and tells the phone about the urgent ones: known to be exploited, or likely to be soon.
Env: LOGS (VictoriaLogs), DATA (the edge's copy), NTFY (the topic's URL), UI (Grafana's site, ends in /), EPSS (the
likelihood that is urgent), IGNORE (JSON, CVE to reason), CREDENTIALS_DIRECTORY (ntfy-password), STATE_DIRECTORY
"""
import base64
import csv
import gzip
import io
import json
import lzma
import os
import pathlib
import re
import shutil
import tempfile
import time
import urllib.parse
import urllib.request
import zipfile

import matching

# Hosts send their list every day. One that was off for a week drops out, HostNotReporting has told of it.
INVENTORY_DAYS = 8
STALE_DAYS = 10
# ntfy turns a message over 4096 bytes into an attachment.
SHOWN = 8


def fetch(url, file, data=None, headers=None):
    request = urllib.request.Request(url, data, headers or {})  # noqa: S310
    with urllib.request.urlopen(request, timeout=300) as answer:  # noqa: S310
        shutil.copyfileobj(answer, file)
    file.seek(0)
    return file


def query(logsql):
    """The lines a LogsQL query finds."""
    data = urllib.parse.urlencode({"query": logsql}).encode()
    with tempfile.TemporaryFile() as file:
        for line in fetch(f"{os.environ['LOGS']}/select/logsql/query", file, data):
            yield json.loads(line)


def inventories():
    """{host: (packages, patched)}, each from the host's newest complete list."""
    runs = {}
    for line in query(f'_time:{INVENTORY_DAYS}d SYSLOG_IDENTIFIER:="package-inventory" | fields _HOSTNAME, _msg'):
        found = re.fullmatch(r"packages (\d+) (\d+)/(\d+) (.*)", line.get("_msg", ""))
        if found:
            run, part, parts, entries = found.groups()
            runs.setdefault((line["_HOSTNAME"], int(run)), {})[int(part)] = (int(parts), entries.split())
    hosts = {}
    for (host, _), lines in sorted(runs.items()):
        if any(len(lines) != parts for parts, _ in lines.values()):
            continue
        entries = [entry for _, some in lines.values() for entry in some]
        packages = {matching.split_name(entry) for entry in entries if "!" not in entry} - {None}
        hosts[host] = packages, {tuple(entry.split("!", 1)) for entry in entries if "!" in entry}
    return hosts


def senders():
    """Every host whose journal arrives."""
    found = query('_time:2d SYSLOG_IDENTIFIER:="systemd" | stats by (_HOSTNAME) count() lines')
    return {line["_HOSTNAME"] for line in found if line.get("_HOSTNAME")}


def scan(hosts, aliases, ignored):
    """{(package, version, cve): {hosts, score, epss, exploited}}, and when the edge fetched the data."""
    wanted = {}
    for package, version in {p for packages, _ in hosts.values() for p in packages}:
        products, targets = matching.products_of(package, aliases)
        for product in products:
            wanted.setdefault(product, []).append((package, version, targets))

    def data(name, file):
        return fetch(f"{os.environ['DATA']}/{name}", file)

    index = json.load(data("index.json", io.BytesIO()))
    exploited = {v["cveID"] for v in json.load(data("kev.json", io.BytesIO()))["vulnerabilities"]}
    with gzip.open(data("epss.csv.gz", io.BytesIO()), "rt") as file:
        likely = {row[0]: float(row[1]) for row in csv.reader(file) if row[0].startswith("CVE-")}

    findings = {}
    for name in index["nvd"]:
        with tempfile.TemporaryFile() as raw, lzma.open(data(name, raw), "rt", encoding="utf-8") as file:
            for cve in matching.stream(file, "cve_items"):
                if cve["id"] in ignored:
                    continue
                for package, version in matching.affected(cve, wanted):
                    names = matching.names_of(package)
                    where = [host for host, (packages, patched) in hosts.items() if (package, version) in packages
                             and not any((name, cve["id"]) in patched for name in names)]
                    if where:
                        findings[package, version, cve["id"]] = {
                            "hosts": sorted(where), "score": matching.score(cve),
                            "epss": likely.get(cve["id"], 0.0), "exploited": cve["id"] in exploited,
                        }
    with tempfile.TemporaryFile() as raw, zipfile.ZipFile(data("kernel.zip", raw)) as records:
        known = set(records.namelist())
        for package, version, name in [key for key in findings if key[0] == "linux" and f"{key[2]}.json" in known]:
            if matching.kernel_affected(json.loads(records.read(f"{name}.json")), version) is False:
                del findings[package, version, name]
    return findings, index["fetched"]


def host_names(names, everyone=()):
    if len(names) > 3 and set(names) == set(everyone):
        return f"all {len(names)} hosts"
    return ", ".join(names) if len(names) <= 6 else f"{', '.join(names[:5])} and {len(names) - 5} more"


def paragraphs(urgent, reported, hosts):
    """One for each package: its versions, where it runs, why it is urgent. The worst come first."""
    packages = {}
    for (package, version, cve), finding in urgent.items():
        packages.setdefault(package, []).append((not finding["exploited"], -finding["epss"], cve, version, finding))
    texts = []
    for package, found in sorted(packages.items(), key=lambda item: min(f[:3] for f in item[1])):
        _, _, cve, _, worst = min(found, key=lambda f: f[:3])
        why = "Attackers use it" if worst["exploited"] else f"{worst['epss']:.0%} chance of attacks within 30 days"
        cves = {f[2] for f in found}
        more = f" and {len(cves) - 1} more" if len(cves) > 1 else ""
        new = " New." if any(f"{package} {name}" not in reported for name in cves) else ""
        versions = ", ".join(sorted({f[3] for f in found}, key=matching.version_key))
        where = sorted({host for f in found for host in f[4]["hosts"]})
        texts.append(f"{package} {versions} on {host_names(where, hosts)}\n{why}: {cve}{more}.{new}")
    if len(texts) > SHOWN:
        texts[SHOWN:] = [f"{len(texts) - SHOWN} more packages, tap for the list."]
    return texts


def notify(title, body, urgent):
    password = pathlib.Path(os.environ["CREDENTIALS_DIRECTORY"], "ntfy-password").read_text().strip()
    account = base64.b64encode(f"alertmanager:{password}".encode()).decode()
    logsql = urllib.parse.quote('SYSLOG_IDENTIFIER:="vulnerability-scan"', safe="")
    fetch(os.environ["NTFY"], io.BytesIO(), body.encode(), {
        "Authorization": f"Basic {account}",
        "Title": title,
        "Priority": "high" if urgent else "default",
        "Tags": "shield",
        "Click": f"{os.environ['UI']}select/vmui/?#/?query={logsql}&g0.range_input=7d",
    })


def main():
    aliases = json.loads(pathlib.Path(__file__).with_name("products.json").read_text())
    limit = float(os.environ["EPSS"])
    hosts = inventories()
    findings, fetched = scan(hosts, aliases, json.loads(os.environ["IGNORE"]))
    age = (time.time() - fetched) / 86400

    for (package, version, cve), f in sorted(findings.items(), key=lambda f: (not f[1]["exploited"], -f[1]["epss"], f[0])):
        used = ", exploited" if f["exploited"] else ""
        print(f"{cve} {package} {version}: CVSS {f['score']}, EPSS {f['epss']:.1%}{used}, on {', '.join(f['hosts'])}")
    urgent = {key: f for key, f in findings.items() if f["exploited"] or f["epss"] >= limit}
    unchecked = sorted(senders() - set(hosts))
    print(f"{len(hosts)} hosts checked, {len(findings)} findings, {len(urgent)} urgent, "
          f"not checked: {', '.join(unchecked) or 'none'}, data {age:.0f} days old")

    state = pathlib.Path(os.environ["STATE_DIRECTORY"], "reported.json")
    reported = set(json.loads(state.read_text())) if state.exists() else set()
    problems = []
    if unchecked:
        problems.append(f"Not checked, they sent no package list: {host_names(unchecked)}. Deploy them.")
    if age > STALE_DAYS:
        problems.append(f"The vulnerability data is {age:.0f} days old, see vulnerability-data.service on the edge.")
    if urgent:
        count = len({key[0] for key in urgent})
        title = f"{count} vulnerable package{'s' if count > 1 else ''} to update"
        advice = "Merge the flake.lock update, then deploy these hosts. A kernel needs a reboot."
        notify(title, "\n\n".join([*paragraphs(urgent, reported, hosts), advice, *problems]), True)
    elif problems:
        notify("Vulnerability scan incomplete", "\n\n".join(["Nothing urgent in what it checked.", *problems]), False)
    state.write_text(json.dumps(sorted({f"{package} {cve}" for package, _, cve in urgent})))


if __name__ == "__main__":
    main()
