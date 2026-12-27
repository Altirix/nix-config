import json
import re
import shlex
import tempfile


# tests/monitoring.nix: a collector and one sender.

def grafana(path, user=None, node=None, method="GET", data=None):
    """Status and body of a request to the query port on the collector: Grafana, and the UIs under it."""
    node = node or sender
    host = "127.0.0.1" if node is collector else "collector"
    header = f"-H 'X-Forwarded-User: {user}'" if user else ""
    body = f"-H 'Content-Type: application/json' --data-raw '{data}'" if data is not None else ""
    out = node.succeed(f"curl -sS -X {method} -o /tmp/body -w '%{{http_code}}' {header} {body} 'http://{host}:9427{path}'")
    return int(out), node.succeed("cat /tmp/body")


start_all()
for unit in ("victorialogs", "victoriametrics", "vmalert", "grafana", "nginx", "alertmanager"):
    collector.wait_for_unit(f"{unit}.service")
collector.wait_for_open_port(9427)
collector.wait_for_open_port(9428)
sender.wait_for_unit("vmagent.service")
sender.wait_for_unit("prometheus-node-exporter.service")
sender.wait_for_unit("ntfy-sh.service")
sender.wait_for_open_port(2586)


def ntfy(account=None):
    """Status and body of reading the alerts topic as an account, PHONE or ALERTMANAGER (user:password)."""
    auth = f"-u '{account}'" if account else ""
    out = sender.succeed(
        f"curl -sS -o /tmp/ntfy -w '%{{http_code}}' {auth} 'http://127.0.0.1:2586/alerts/json?poll=1&since=all'"
    )
    return int(out), sender.succeed("cat /tmp/ntfy")


with subtest("the sender's journal reaches VictoriaLogs"):
    sender.succeed("logger -t monitoring-test hello-from-sender")
    collector.wait_until_succeeds(
        "curl -sf http://127.0.0.1:9427/select/logsql/query"
        " --data-urlencode 'query=_HOSTNAME:sender SYSLOG_IDENTIFIER:\"monitoring-test\"'"
        " | grep -q hello-from-sender",
        timeout=180,
    )

with subtest("agents read the logs over MCP, and the server reaches nothing but the query port"):
    collector.wait_for_unit("mcp-victorialogs.service")
    collector.wait_for_open_port(8119)
    calls = [
        ["tools/list", {}],
        ["tools/call", {"name": "query", "arguments": {
            "query": "_HOSTNAME:sender SYSLOG_IDENTIFIER:\"monitoring-test\"", "start": "2020-01-01T00:00:00Z", "limit": 5}}],
    ]
    out = json.loads(sender.succeed(f"mcp-call http://collector:8119/mcp {shlex.quote(json.dumps(calls))}"))
    tools = {t["name"] for t in out["results"][0]["tools"]}
    assert {"query", "hits", "streams", "documentation"} <= tools and "flags" not in tools, tools
    answer = "\n".join(c.get("text", "") for c in out["results"][1]["content"])
    assert not out["results"][1].get("isError") and "hello-from-sender" in answer, answer
    # As the server's user: the query port answers, VictoriaLogs itself (which also takes writes) is out of reach.
    as_server = "runuser -u mcp-victorialogs -- curl -sf -o /dev/null -m 10"
    collector.succeed(f"{as_server} 'http://127.0.0.1:9427/select/logsql/query?query=*&limit=1'")
    collector.succeed("curl -sf -o /dev/null http://127.0.0.1:9429/health", "curl -sf -o /dev/null http://127.0.0.1:8428/health")
    for port in (9429, 8428):
        collector.fail(f"{as_server} http://127.0.0.1:{port}/health")

with subtest("the sender's metrics reach VictoriaMetrics, named after the host"):
    collector.wait_until_succeeds(
        "curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode 'query=up{job=\"node\",instance=\"sender\"}'"
        " | jq -e '.data.result[0].value[1] == \"1\"'",
        timeout=300,
    )
    # Only active and failed of a unit's states are kept (metrics.nix).
    states = collector.succeed(
        "curl -sf http://127.0.0.1:8428/api/v1/query"
        " --data-urlencode 'query=count by (state) (node_systemd_unit_state{instance=\"sender\"})'"
        " | jq -r '.data.result[].metric.state' | sort"
    ).split()
    assert states == ["active", "failed"], states

with subtest("a failed unit shows as failed"):
    sender.fail("systemd-run --wait --unit=monitoring-test-fail false")
    collector.wait_until_succeeds(
        "curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode"
        " 'query=node_systemd_unit_state{instance=\"sender\",name=\"monitoring-test-fail.service\",state=\"failed\"}'"
        " | jq -e '.data.result[0].value[1] == \"1\"'",
        timeout=300,
    )

with subtest("a sender can write, never read"):
    for path in ("/select/logsql/query?query=*", "/api/v1/query?query=up", "/api/v1/export", "/internal/force_merge"):
        status = sender.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' 'http://collector:9428{path}'")
        assert status == "404", (path, status)

with subtest("the collector names a sender by its address, whatever name it claims"):
    def labels_of(name):
        """The labels of each series with this name."""
        out = collector.succeed(f"curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode query={name}")
        return [r["metric"] for r in json.loads(out)["data"]["result"]]

    def logs(query):
        """The lines this query finds."""
        out = collector.succeed(
            f"curl -sf http://127.0.0.1:9427/select/logsql/query --data-urlencode {shlex.quote('query=' + query)}"
        )
        return [json.loads(line) for line in out.splitlines()]

    # An address no host has.
    unknown = "192.168.1.77"
    sender.succeed(f"ip addr add {unknown}/24 dev eth1")

    # A journal that says it is the collector's, and the router's. The arguments and headers ask for the same.
    upload = "http://collector:9428/insert/journald/upload"
    header = "-H 'Content-Type: application/vnd.fdo.journal'"
    claim = "-H 'VL-Extra-Fields: _HOSTNAME=collector'"
    for name, args in (
        ("forged-body", upload),
        ("forged-args", f"{claim} '{upload}?extra_fields=_HOSTNAME=collector&ignore_fields=none'"),
        ("forged-unknown", f"--interface {unknown} {upload}"),
    ):
        entry = f"__REALTIME_TIMESTAMP=$(date +%s)000000\\n_HOSTNAME=collector\\nhostname=MikroTik\\nMESSAGE={name}\\n\\n"
        sender.succeed(f"printf \"{entry}\" | curl -sf {header} --data-binary @- {args}")
        want = unknown if name == "forged-unknown" else "sender"
        collector.wait_until_succeeds(
            f"curl -sf http://127.0.0.1:9427/select/logsql/query --data-urlencode 'query=_msg:={name}' | grep -q {name}",
            timeout=60,
        )
        lines = logs(f"_msg:={name}")
        assert [(line["_HOSTNAME"], line.get("hostname")) for line in lines] == [(want, None)], lines
        assert "collector" not in lines[0]["_stream"], lines

    # Its own vmagent passes on what it is given. The odd label is what config/relabel.yml drops.
    forged = {"__name__": "forged_metric", "instance": "collector", "\0\1\0": "x"}
    sample = json.dumps({"metric": forged, "values": [1], "timestamps": [0]}).replace("[0]", "[$(date +%s)000]")
    sample = sample.replace("\\", "\\\\").replace('"', '\\"')
    sender.succeed(f'echo "{sample}" | curl -sf --data-binary @- http://127.0.0.1:8429/api/v1/import')
    collector.wait_until_succeeds(
        "curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode query=forged_metric | grep -q forged_metric",
        timeout=120,
    )
    assert labels_of("forged_metric") == [{"__name__": "forged_metric", "instance": "sender"}], labels_of("forged_metric")
    assert labels_of("'forged_metric{instance=\"collector\"}'") == [], labels_of("forged_metric")

    # The collector's own vmagent names what it polls: the router, the honeypot.
    collector.succeed(
        "curl -sf http://127.0.0.1:8429/api/v1/import/prometheus --data-binary 'polled_metric{instance=\"router\"} 1'"
    )
    collector.wait_until_succeeds(
        "curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode query=polled_metric | grep -q '\"router\"'",
        timeout=120,
    )

    # The databases' other protocols are closed.
    for path in ("/insert/jsonline", "/insert/loki/api/v1/push", "/insert/native", "/insert/elasticsearch/_bulk"):
        status = sender.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' -d '{{}}' 'http://collector:9428{path}'")
        assert status == "404", (path, status)
    sender.succeed(f"ip addr del {unknown}/24 dev eth1")

with subtest("vmalert has the rules, and VictoriaMetrics passes them on"):
    rules = collector.succeed(
        "curl -sf http://127.0.0.1:8428/api/v1/rules | jq -r '.data.groups[].rules[].name' | sort"
    ).split()
    # Ours and Ceph's own (collector.ceph).
    names = ("Watchdog", "HostNotReporting", "SystemdUnitFailed", "SystemdUnitRestarting", "DiskFull", "ClockSkew", "OOMKill", "BackupStale")
    names += ("SiteDown", "CertificateExpiring", "PostgresDown", "CephHealthError", "CephOSDDown")
    names += ("RouterUnreachable", "GpuHot", "AlertmanagerNotificationsFailing", "VmagentBacklog")
    names += ("McpTargetDown", "McpProbeStale", "PrintFailed", "PrintPaused")
    names += ("HypervisorMemoryLow", "HypervisorMemoryCritical")
    for name in names:
        assert name in rules, rules

with subtest("the monitoring stack reports on itself"):
    for job, instance in (("vmagent", "sender"), ("victoriametrics", "collector"), ("victorialogs", "collector"),
                          ("vmalert", "collector"), ("alertmanager", "collector")):
        collector.wait_until_succeeds(
            "curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode"
            f" 'query=up{{job=\"{job}\",instance=\"{instance}\"}}' | jq -e '.data.result[0].value[1] == \"1\"'",
            timeout=180,
        )

with subtest("site checks: a site that answers passes, one that doesn't fails"):
    for target, success in (("http://127.0.0.1:2586/v1/health", "1"), ("http://127.0.0.1:1/", "0")):
        collector.wait_until_succeeds(
            "curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode"
            f" 'query=probe_success{{job=\"probe\",instance=\"sender\",target=\"{target}\"}}'"
            f" | jq -e '.data.result[0].value[1] == \"{success}\"'",
            timeout=300,
        )

with subtest("status page: a site that answers is up, one that doesn't is down, on loopback only"):
    for name, success in (("ntfy", "true"), ("nothing", "false")):
        sender.wait_until_succeeds(
            "curl -sf http://127.0.0.1:8085/api/v1/endpoints/statuses"
            f" | jq -e '.[] | select(.name == \"{name}\") | .results[-1].success == {success}'",
            timeout=300,
        )
    sender.succeed("curl -sf http://127.0.0.1:8085/ | grep -qi '<html'")
    sender.succeed("ss -Htln 'sport = :8085' | grep -q '127.0.0.1:8085'")
    sender.fail("ss -Htln 'sport = :8085' | grep -vq '127.0.0.1:8085'")

with subtest("PostgreSQL reports, and its exporter reads statistics, never a table"):
    collector.wait_until_succeeds(
        "curl -sf http://127.0.0.1:8428/api/v1/query"
        " --data-urlencode 'query=pg_up{job=\"postgres\",instance=\"sender\"}'"
        " | jq -e '.data.result[0].value[1] == \"1\"'",
        timeout=300,
    )
    sender.succeed("sudo -u postgres psql -c 'CREATE TABLE secret (x int)'")
    sender.fail("sudo -u postgres-exporter psql -d postgres -c 'SELECT * FROM secret'")

with subtest("ntfy: only the phone reads, only Alertmanager publishes"):
    for account in (None, ALERTMANAGER):
        status, _ = ntfy(account)
        assert status in (401, 403), (account, status)
    status, _ = ntfy(PHONE)
    assert status == 200, status
    sender.fail(f"curl -sf -u '{PHONE}' -d spoofed http://127.0.0.1:2586/alerts")
    sender.fail("curl -sf -d spoofed http://127.0.0.1:2586/alerts")

with subtest("ntfy: an alert sent to Alertmanager reaches the phone's topic"):
    collector.succeed(
        "curl -sf -H 'Content-Type: application/json' http://127.0.0.1:9093/alertmanager/api/v2/alerts"
        " -d '[{\"labels\": {\"alertname\": \"MonitoringTest\", \"instance\": \"sender\"},"
        " \"annotations\": {\"summary\": \"from the test\"}}]'"
    )
    sender.wait_until_succeeds(
        f"curl -sf -u '{PHONE}' 'http://127.0.0.1:2586/alerts/json?poll=1&since=all'"
        " | jq -e 'select(.title | test(\"Alert: MonitoringTest\")) | .message | test(\"from the test\")'",
        timeout=300,
    )

with subtest("watchdog: heartbeats arrive, their silence and return reach the phone"):
    bearer = "Authorization: Bearer $(cat /var/lib/ntfy-watchdog-token/token)"
    sender.wait_until_succeeds(
        f"curl -sf -H \"{bearer}\" 'http://127.0.0.1:2586/heartbeat/json?poll=1&since=all'"
        " | jq -e 'select(.title | test(\"Watchdog\"))'",
        timeout=300,
    )
    # The unit as the timer runs it: heartbeats came within 15m, nothing is sent. Started with ntfy stopped, as a
    # deploy does: the unit pulls ntfy in and runs while it is still starting.
    sender.succeed("systemctl stop ntfy-sh.service")
    sender.succeed("systemctl start ntfy-watchdog.service")
    status, body = ntfy(PHONE)
    assert "Monitoring is silent" not in body, body
    # The same script with a window no heartbeat falls in, then one they do.
    script = "$(systemctl show -P ExecStart ntfy-watchdog.service | sed -n 's/.*path=\\([^ ;]*\\).*/\\1/p')"
    run = (
        "systemd-run --wait -p DynamicUser=yes -p StateDirectory=ntfy-watchdog"
        " -p LoadCredential=token:/var/lib/ntfy-watchdog-token/token -E NTFY=http://127.0.0.1:2586"
    )
    sender.succeed(f"{run} -E SILENCE=1s {script}")
    sender.wait_until_succeeds(
        f"curl -sf -u '{PHONE}' 'http://127.0.0.1:2586/alerts/json?poll=1&since=all'"
        " | jq -e 'select(.title == \"Monitoring is silent\")'",
        timeout=60,
    )
    sender.succeed(f"{run} -E SILENCE=1h {script}")
    sender.wait_until_succeeds(
        f"curl -sf -u '{PHONE}' 'http://127.0.0.1:2586/alerts/json?poll=1&since=all'"
        " | jq -e 'select(.title == \"Monitoring is back\")'",
        timeout=60,
    )

# A fresh database runs its migrations first, minutes without KVM.
collector.wait_for_open_port(3000, timeout=1200)

with subtest("Grafana: a front door's user gets in, with the role"):
    status, body = grafana("/api/user", user="alice")
    assert status == 200 and '"login":"alice"' in body, (status, body)
    status, body = grafana("/api/user/orgs", user="alice")
    assert status == 200 and '"role":"Editor"' in body, (status, body)

with subtest("Grafana: no user without a front door, whatever the header says"):
    status, _ = grafana("/api/user")
    assert status == 401, status
    status, _ = grafana("/api/user", user="alice", node=collector)
    assert status == 401, status

with subtest("the UIs on the query port: they read, and only a front door's user silences"):
    # As the edge reaches them: VictoriaMetrics' vmui and its API, vmalert's rules through it, Alertmanager's.
    status, body = grafana("/metrics/vmui/", user="alice")
    assert status == 200 and "<html" in body.lower(), status
    status, body = grafana("/metrics/prometheus/api/v1/query_range?query=up&start=-5m&step=60", user="alice", method="POST")
    assert status == 200 and '"result":[{' in body, (status, body)
    status, body = grafana("/metrics/prometheus/vmalert/api/v1/rules", user="alice")
    assert status == 200 and "Watchdog" in body, (status, body)
    status, body = grafana("/alertmanager/api/v2/status", user="alice")
    assert status == 200 and "versionInfo" in body, (status, body)
    # Nothing that writes, deletes or manages gets through, whoever asks.
    for method, path in (("GET", "/metrics/api/v1/admin/tsdb/delete_series?match[]=up"),
                         ("POST", "/metrics/api/v1/import"), ("GET", "/metrics/internal/force_flush"),
                         ("GET", "/metrics/snapshot/create"), ("POST", "/alertmanager/api/v2/alerts")):
        status, body = grafana(path, user="alice", method=method, data="[]" if method == "POST" else None)
        assert status == 403, (method, path, status, body)
    status, body = grafana("/metrics/prometheus/api/v1/query?query=count(up)", user="alice")
    assert '"result":[{' in body, body
    # A silence: the front door's user adds and expires it. The same request from anywhere else is refused.
    silence = json.dumps({"matchers": [{"name": "alertname", "value": "Test", "isRegex": False, "isEqual": True}],
                          "startsAt": "2026-01-01T00:00:00Z", "endsAt": "2099-01-01T00:00:00Z",
                          "createdBy": "alice", "comment": "test"})
    status, body = grafana("/alertmanager/api/v2/silences", user="alice", method="POST", data=silence)
    assert status == 200, (status, body)
    sid = json.loads(body)["silenceID"]
    status, body = grafana("/alertmanager/api/v2/silences", user="alice", node=collector, method="POST", data=silence)
    assert status == 403, (status, body)
    status, body = grafana(f"/alertmanager/api/v2/silence/{sid}", user="alice", node=collector, method="DELETE")
    assert status == 403, (status, body)
    status, body = grafana(f"/alertmanager/api/v2/silence/{sid}", user="alice", method="DELETE")
    assert status == 200, (status, body)

with subtest("Grafana: the provisioned datasources and dashboards"):
    status, body = grafana("/api/datasources", user="alice")
    assert status == 200 and '"uid":"victoriametrics"' in body and '"uid":"victorialogs"' in body, (status, body)
    status, body = grafana("/api/search?type=dash-db", user="alice")
    uids = ("homelab-hosts", "homelab-logs", "homelab-sites", "homelab-router", "homelab-edge")
    uids += ("homelab-mcp", "homelab-llm", "homelab-printers")
    for uid in (*uids, "rYdddlPWk"):  # rYdddlPWk: Node Exporter Full
        assert f'"uid":"{uid}"' in body, (uid, status, body)
    for folder in ("Homelab", "Ceph", "Monitoring"):
        assert f'"folderTitle":"{folder}"' in body, (folder, body)
    assert '"uid":"edtb0oxdq"' in body, body  # Ceph - Cluster, from Ceph's source
    assert '"uid":"wGgaPlciz"' in body, body  # Postgres Overview, from postgres_exporter's source
    assert '"uid":"bGY-LSB7k"' in body, body  # Incus, from Incus's source
    assert '"uid":"vlvPlrgnk"' in body, body  # NVIDIA GPU, from nvidia_gpu_exporter's source
    # VictoriaMetrics, vmagent, vmalert, VictoriaLogs and ntfy, from their sources.
    for uid in ("wNf0q_kZk", "G7Z9GzMGz", "LzldHAVnz", "OqPIZTX4z", "TO6HgexVz"):
        assert f'"uid":"{uid}"' in body, (uid, body)
    # Each of the stack's own finds its job: without one, every panel on it is empty.
    for uid, job in (("wNf0q_kZk", "victoriametrics"), ("G7Z9GzMGz", "vmagent"), ("LzldHAVnz", "vmalert"),
                     ("OqPIZTX4z", "victorialogs")):
        status, body = grafana(f"/api/dashboards/uid/{uid}", user="alice")
        assert status == 200, (uid, status, body)
        choice = next(v for v in json.loads(body)["dashboard"]["templating"]["list"] if v["name"] == "job")
        series = choice["query"]["query"].removeprefix("label_values(").removesuffix(", job)")
        collector.wait_until_succeeds(
            f"curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode {shlex.quote('query=' + series)}"
            f" | jq -e '.data.result[0].metric.job == \"{job}\"'",
            timeout=180,
        )
    # Both sources answer through Grafana, the VictoriaLogs plugin is loaded.
    status, body = grafana(
        "/api/datasources/proxy/uid/victoriametrics/api/v1/query?query=up%7Binstance%3D%22sender%22%7D", user="alice"
    )
    assert status == 200 and '"sender"' in body, (status, body)
    status, body = grafana("/api/datasources/uid/victorialogs/health", user="alice")
    assert status == 200 and '"OK"' in body, (status, body)

with subtest("Edge traffic: each panel's query reads the edge's access lines"):
    # As services/web's access-log.conf writes them. The edge's own nginx is tested in tests/web.nix.
    common = {"method": "GET", "bytes": 120, "duration": 0.012, "agent": "test"}
    for line in (
        {"site": "ntfy.test", "client": "192.0.2.7", "user": "phone", "path": "/alerts/json", "status": 200},
        {"site": "ntfy.test", "client": "192.0.2.8", "path": "/wp-login.php", "status": 401},
        {"site": "wiki.test", "client": "192.0.2.7", "user": "alice", "path": "/", "status": 502},
    ):
        sender.succeed(f"logger -t nginx_access {shlex.quote(json.dumps(common | line))}")
    status, body = grafana("/api/dashboards/uid/homelab-edge", user="alice")
    assert status == 200, (status, body)
    targets = {p["title"]: p["targets"][0] for p in json.loads(body)["dashboard"]["panels"]}

    def logsql(title):
        """What VictoriaLogs answers to the panel's query, over the last hour, with the dashboard's defaults."""
        target = targets[title]
        query = target["expr"].replace("$site", ".*").replace("$client", ".*")
        endpoint, args = {
            "stats": ("stats_query", ""),
            "statsRange": ("stats_query_range", '-d "start=$(($(date +%s) - 3600))" -d step=5m'),
            "instant": ("query", '-d "start=$(($(date +%s) - 3600))"'),
        }[target["queryType"]]
        return collector.succeed(
            f"curl -sf http://127.0.0.1:9427/select/logsql/{endpoint} {args}"
            f" --data-urlencode {shlex.quote('query=' + query)}"
        )

    collector.wait_until_succeeds(
        "curl -sf http://127.0.0.1:9427/select/logsql/query --data-urlencode 'query=SYSLOG_IDENTIFIER:nginx_access'"
        " | grep -q wiki.test",
        timeout=180,
    )
    # Every panel's query is valid LogsQL.
    answers = {title: logsql(title) for title in targets}

    def stat(title):
        return json.loads(answers[title])["data"]["result"][0]["value"][1]

    assert (stat("Requests"), stat("Clients"), stat("Refused"), stat("Server errors")) == ("3", "2", "1", "1"), answers
    sites = {r["metric"]["site"] for r in json.loads(answers["Sites"])["data"]["result"]}
    assert sites == {"ntfy.test", "wiki.test"}, answers["Sites"]
    failed = [json.loads(line) for line in answers["Failed requests (5xx)"].splitlines()]
    assert len(failed) == 1 and '"status": 502' in failed[0]["_msg"], answers["Failed requests (5xx)"]

with subtest("MCP and LLM: each panel's query and each MCP alert reads what the exporters write"):
    # Two scrapes of each recorded /metrics, 2 and 1 minutes ago: counters and histograms grow, gauges stay, and the
    # probe's last run is the scrape's own time, as the probe writes it.
    now = int(collector.succeed("date +%s"))
    lines = []
    for name in ("agentgateway.prom", "bifrost.prom", "mcp-probe.prom"):
        for line in open(f"{FIXTURES}/{name}"):
            if line.startswith("#") or not line.strip():
                continue
            series, value = line.rsplit(" ", 1)
            metric = series.split("{")[0]
            for scrape, ago in enumerate((120, 60), start=1):
                if metric.endswith("_timestamp_seconds"):
                    v = now - ago
                elif metric.endswith(("_total", "_bucket", "_count", "_sum")):
                    v = float(value) * scrape
                else:
                    v = float(value)
                lines.append(f"{series} {v} {(now - ago) * 1000}")
    # As a file: inline, the lines are too long for one command.
    with tempfile.NamedTemporaryFile("w", suffix=".prom", delete=False) as recorded:
        recorded.write("\n".join(lines) + "\n")
    collector.copy_from_host(recorded.name, "/root/recorded.prom")
    collector.succeed("curl -sf --data-binary @/root/recorded.prom http://127.0.0.1:8428/api/v1/import/prometheus")
    collector.succeed("curl -sf -X POST http://127.0.0.1:8428/internal/force_flush")

    def promql(expr):
        """The query with the dashboard's ranges filled in, quoted for curl."""
        return shlex.quote(expr.replace("$__range", "1h").replace("$__rate_interval", "5m"))

    def query(expr):
        """VictoriaMetrics' answer now."""
        body = collector.succeed(f"curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode query={promql(expr)}")
        return json.loads(body)["data"]["result"]

    for uid in ("homelab-mcp", "homelab-llm"):
        status, body = grafana(f"/api/dashboards/uid/{uid}", user="alice")
        assert status == 200, (uid, status, body)
        for panel in json.loads(body)["dashboard"]["panels"]:
            for target in panel.get("targets", []):
                # Without the fallback to 0, the panel has to find the series itself.
                expr = target["expr"].removesuffix(" or vector(0)")
                collector.wait_until_succeeds(
                    f"curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode query={promql(expr)}"
                    " | jq -e '.data.result | length > 0'",
                    timeout=60,
                )

    # The rules as vmalert runs them: the endpoint that doesn't answer is down, the probe that just ran isn't stale.
    rules = json.loads(collector.succeed("curl -sf http://127.0.0.1:8428/api/v1/rules"))
    exprs = {r["name"]: r["query"] for g in rules["data"]["groups"] if g["name"] == "mcp" for r in g["rules"]}
    down = query(exprs["McpTargetDown"])
    probed = query("mcp_probe_up")
    assert {r["metric"]["target"] for r in down} == {r["metric"]["target"] for r in probed if r["value"][1] == "0"}, down
    assert down and len(down) < len(probed), (down, probed)
    assert query(exprs["McpProbeStale"]) == [], exprs

with subtest("disks: ZFS' errors on one disk, a degraded pool, and a disk that no longer answers SMART"):
    # The test runs the job itself, the timer would put its own values back.
    sender.succeed("systemctl stop disk-metric.timer")
    sender.succeed(
        "zpool create tank mirror /dev/vdb /dev/vdc",
        "dd if=/dev/urandom of=/tank/file bs=1M count=100 conv=fsync",
        "systemctl start disk-metric.service",
    )
    metrics = "/var/lib/node-exporter-textfile/disks.prom"
    body = sender.succeed(f"cat {metrics}")
    assert 'homelab_zpool_disk_errors{zpool="tank",disk="vdc",kind="checksum"} 0' in body, body
    assert re.search(r'homelab_disk_smart_readable{.*serial="TESTNVME"} 1', body), body
    assert re.search(r'homelab_disk_media_errors{.*serial="TESTNVME"} 0', body), body
    assert re.search(r'homelab_disk_wear_percent{.*serial="TESTNVME"} 0', body), body

    rules = json.loads(collector.succeed("curl -sf http://127.0.0.1:8428/api/v1/rules"))
    disk_rules = {r["name"]: r["query"] for g in rules["data"]["groups"] if g["name"] == "disks" for r in g["rules"]}

    def finds(expr, label):
        """Waits until the query answers with a series that has the label, name="value"."""
        name, value = label.split("=")
        collector.wait_until_succeeds(
            f"curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode query={shlex.quote(expr)}"
            f" | jq -e '.data.result[] | select(.metric.{name} == {value})'",
            timeout=240,
        )

    finds("homelab_disk_smart_readable == 1", 'serial="TESTNVME"')
    # smartctl_exporter has the disk twice: found by itself, and by its name in smartTypes.
    finds("count by (serial_number) (smartctl_device) == 2", 'serial_number="TESTNVME"')
    finds('node_zfs_zpool_state{state="online"} == 1', 'zpool="tank"')
    for name in ("ZpoolDiskErrors", "SmartUnreadable", "NvmeMediaErrors", "NvmeWornOut"):
        found = collector.succeed(
            f"curl -sf http://127.0.0.1:8428/api/v1/query --data-urlencode query={shlex.quote(disk_rules[name])}"
        )
        assert json.loads(found)["data"]["result"] == [], (name, found)

    # Half of one disk overwritten: the mirror repairs it from the other and counts the errors.
    sender.succeed(
        "dd if=/dev/urandom of=/dev/vdc bs=1M seek=16 count=128 conv=fsync,notrunc",
        "zpool scrub -w tank",
        "systemctl start disk-metric.service",
    )
    finds(disk_rules["ZpoolDiskErrors"], 'disk="vdc"')
    # Then the disk is gone. The last subtest waits for the phone to hear of it.
    sender.succeed("zpool offline tank vdc")
    finds(disk_rules["ZpoolNotOnline"], 'state="degraded"')
    # QEMU's disk can't fail SMART, so its series say it.
    sender.succeed(
        f"sed -i -E '/^homelab_disk_smart_readable/s/ 1$/ 0/; /^homelab_disk_media_errors/s/ 0$/ 3/;"
        f" /^homelab_disk_wear_percent/s/ 0$/ 95/' {metrics}"
    )
    for name in ("SmartUnreadable", "NvmeMediaErrors", "NvmeWornOut"):
        finds(disk_rules[name], 'serial="TESTNVME"')

with subtest("Grafana's secret key is made once and kept"):
    key = collector.succeed("cat /var/lib/grafana/secret-key")
    assert len(key.strip()) == 64, key
    collector.succeed("systemctl restart grafana")
    collector.wait_for_unit("grafana.service")
    assert collector.succeed("cat /var/lib/grafana/secret-key") == key

with subtest("ntfy: vmalert's own alert, the failed unit, reaches the phone"):
    # SystemdUnitFailed fires 5 minutes after the unit failed, Alertmanager waits 30 s to group it.
    sender.wait_until_succeeds(
        f"curl -sf -u '{PHONE}' 'http://127.0.0.1:2586/alerts/json?poll=1&since=all'"
        " | jq -e 'select(.title | test(\"Alert: SystemdUnitFailed\"))'",
        timeout=900,
    )

with subtest("ntfy: the degraded pool and the disk with errors reach the phone"):
    for name in ("ZpoolNotOnline", "ZpoolDiskErrors"):
        sender.wait_until_succeeds(
            f"curl -sf -u '{PHONE}' 'http://127.0.0.1:2586/alerts/json?poll=1&since=all'"
            f" | jq -e 'select(.title | test(\"Alert: {name}\"))'",
            timeout=900,
        )
