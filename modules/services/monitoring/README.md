# monitoring

The lab's logs, metrics and alerts in one place: `hosts/virtual/monitoring` (`10.100.0.11`, shared zone), at
`https://monitoring.peacocks.me` after Kanidm sign-in.

| Part | File | What it does |
|---|---|---|
| Journal | `default.nix` | Every host sends its journal with `systemd-journal-upload`. It resumes where it stopped after an outage. |
| Metrics | `metrics.nix` | Every host runs node_exporter on loopback. vmagent scrapes it each minute and pushes to the collector. It keeps up to 1 GB on disk while the collector is away. |
| Collector | `collector.nix` | VictoriaLogs (logs, 90 days) and VictoriaMetrics (metrics, 1 year), both on loopback, nginx in front. |
| Grafana | `grafana.nix` | Dashboards, Explore and the alert list. Users come from the front door's sign-in. |
| Site checks | `probes.nix`, `config/blackbox.yml` | The edge fetches each of its https sites each minute, as a visitor does. |
| Router | `router.nix`, `config/snmp-auth.yml` | The VM polls the MikroTik router over SNMPv3 each minute. |
| Honeypot | `honeypot.nix` | The VM asks the honeypot's dashboard VM for a few numbers each minute ([contexthole README](../contexthole/README.md#alerts)). |
| Logs for agents | `../mcp/servers/victorialogs.nix` | An MCP server that only reads, at `mcp.peacocks.me/victorialogs/mcp` ([MCP README](../mcp/README.md#logs-victorialogs-8119)). |
| Vulnerability scan | `../vulnerabilities/` | Every Monday, each host's packages against the known vulnerabilities ([its README](../vulnerabilities/README.md)). |
| Alerts | `alerts.nix`, `config/alerts.yml` | vmalert checks the rules each minute. Grafana shows what fires. |

`homelab.monitoring.shipTo` names the collector's host. `modules/default.nix` sets it to `monitoring` on every host,
`modules/wsl.nix` sets it to null.

## What comes in

| Source | How | Where |
|---|---|---|
| Every host's journal | `systemd-journal-upload` | VictoriaLogs |
| The monitoring stack's own metrics: every host's vmagent, and on the VM VictoriaMetrics, VictoriaLogs, vmalert, Alertmanager | their `/metrics`, vmagent | VictoriaMetrics |
| Every host's metrics: CPU, memory, disks, network, systemd units, ZFS, the clock | node_exporter, vmagent | VictoriaMetrics |
| SMART health of the hypervisors' and storage nodes' disks (`metrics.smart`) | smartctl_exporter, vmagent | VictoriaMetrics |
| Each disk's ZFS errors on hosts with ZFS. With `metrics.smart` also which disks answer SMART, NVMe media errors and wear (`disks.nix`) | a file in node_exporter's textfile collector every 5 minutes | VictoriaMetrics |
| Ceph: health, mons, OSDs, PGs, pools, per-image RBD I/O (`homelab.ceph.metrics`) | the mgr's prometheus module on each hypervisor's loopback, vmagent. A standby mgr answers with nothing, so only the active one's metrics are stored | VictoriaMetrics |
| Incus instances on each hypervisor: CPU, memory, disk, network, processes (`homelab.incus.metrics`) | Incus's `/1.0/metrics` with a metrics-only certificate, vmagent ([incus README](../incus/README.md#metrics)) | VictoriaMetrics |
| The printers: Klipper's and the print's state, temperatures, progress, errors on the link to the board, print history (`services/klipper`) | klipper_exporter on loopback, asking Moonraker, vmagent. The label `printer` is the host's name | VictoriaMetrics |
| When each running VM last got its daily snapshot | a file in node_exporter's textfile collector every hour (`services/incus`) | VictoriaMetrics |
| PostgreSQL on every host that runs it (partdb, paperless, inventree, balance with finance): connections, transactions, rows, locks, deadlocks, database sizes, cache hits | postgres_exporter on loopback as the role `postgres-exporter` (`pg_monitor`: statistics, never a table), vmagent (`postgres.nix`) | VictoriaMetrics |
| Backups: when each restic job last succeeded (`restic-backups-offsite`, `-maintenance`) | a line in node_exporter's textfile collector after each success (services/backup) | VictoriaMetrics |
| The vGPU host's card: use, memory, temperature, power, clocks (`services/vgpu`) | nvidia_gpu_exporter on loopback, vmagent | VictoriaMetrics |
| The router: interface traffic and errors, CPU, uptime, health gauges (temperatures, voltages, fans), DHCP leases, tracked connections | snmp_exporter on the VM, SNMPv3 to `10.100.0.1` ([Router](#router-mikrotik)) | VictoriaMetrics |
| The edge's https sites: up or down, HTTP status, certificate end, response time | blackbox exporter on the edge, vmagent ([Site checks](#site-checks)) | VictoriaMetrics |
| agentgateway on the edge: requests and tool calls per route, target, tool and client (`client`: X-MCP-Client, the Kanidm user's name, else their UUID, or `scope:<name>`), latency, rate-limited and refused requests | its stats port, vmagent | VictoriaMetrics |
| The MCP probe on the edge: each audited endpoint up, its tool count, each hub up, the probe's time ([web README](../web/README.md)) | a file in node_exporter's textfile collector every 5 minutes | VictoriaMetrics |
| Bifrost on `llm`: requests, tokens, cost and refusals (402 budget, 429 rate limit) per virtual key, upstream latency and errors per provider and model | its `/metrics` on localhost, vmagent ([bifrost README](../bifrost/README.md#telemetry)) | VictoriaMetrics |
| MCP tool calls through the edge, with arguments and results | agentgateway, OTLP | VictoriaLogs |
| The edge's nginx access log: one JSON line per request (site, client, user, path, status, size, time) | the journal (`nginx_access`, [web README](../web/README.md#logs)) | VictoriaLogs |
| Claude Code's events and metrics | OTLP ([MCP usage](../mcp/README.md#usage)) | VictoriaLogs, VictoriaMetrics |
| The router's log | syslog, UDP `5514`, only from `10.100.0.1` (Altirix/Mikrotik, `victorialogs` logging action) | VictoriaLogs |

A disk that answers SMART only with a device type, such as an NVMe disk in a USB case, needs it in `metrics.smartTypes`.
`modules/compute.nix` sets `sntjmicron` for the hypervisors' JMicron cases. To find the type of another, try
`sudo smartctl -d <type> -i /dev/sdX`.

A service module adds its own exporter with `homelab.monitoring.metrics.scrape.<job> = { port = <port>; };`. vmagent
scrapes `127.0.0.1:<port>/metrics` (`path` and `params` change the query) and labels the series `instance=<hostname>`, which the collector checks
([Names](#names)).

## Site checks

`homelab.monitoring.probes` (`probes.nix`), on in `modules/edge.nix`. The blackbox exporter on the edge's loopback
fetches `https://<first domain>/` of each https site in `homelab.web.sites`. It goes through public DNS and TLS, as
a visitor does. The series get `target=<URL>`.

| Answer | Result |
|---|---|
| 2xx, a redirect, 401, 403 or 404 | passes. A sign-in site answers 302 (to Kanidm), a token site 401, a site with only `locations` 404 |
| 5xx, such as nginx's 502 when the lab service is down | fails |
| no answer in 10 s, a TLS error, an expired certificate | fails |

Redirects are not followed. So a sign-in site shows only that the edge, its certificate and oauth2-proxy work, not
the service behind it: its host's own alerts cover that. Set `homelab.monitoring.probes.targets` to check other
URLs.

The edge checks itself. If the whole edge is down, no check runs: then `HostNotReporting` fires for ionos-de.

## Ports

Everything but the MCP server and syslog listens on loopback. nginx on the VM puts the first two ports on labs:

| Port | Paths | For |
|---|---|---|
| `9428` | `/insert/journald/upload` and `/insert/opentelemetry/v1/logs` (VictoriaLogs), `/api/v1/write` and `/opentelemetry/v1/metrics` (VictoriaMetrics) | every sender. It can add lines and samples, never read or delete them |
| `9427` | `/` (Grafana), `/select/` (VictoriaLogs), `/metrics/` (VictoriaMetrics and vmalert, reads only), `/alertmanager/` (reads; silences from a front door's user only). The UIs are in the table below | the edge's front door, home |
| `8119` | `/mcp` | the edge's MCP site, for agents. It reads logs through `9427` |
| `5514` UDP | syslog | the router only |

A sender can't read, delete or manage data, so a taken host can't clean up after itself. It can't write under another
host's name either ([Names](#names)). It can still flood or forge its own lines and samples.
`mcp-sandbox` sends too, which the router lets it do (`labs: mcp-sandbox ships logs`): a sample that runs there can
reach the insert port and nothing more.

### Names

The collector names a sender by its address. nginx on `9428` looks the address up in every host's
`homelab.monitoring.address`, and has the databases put that name in place of the one that was sent:

| Sender | `_HOSTNAME` (logs) | `instance` (metrics) |
|---|---|---|
| A host with a fixed address: labs, mgmt, the edge's end of the tunnel | its name | its name |
| Any other address: the `sbc` hosts and home's machines, on DHCP | the address, such as `10.10.0.20` | the address |
| The monitoring VM itself | `monitoring` | as sent: its vmagent also reports `router` and `contexthole` |

To give a host on DHCP its name, make its lease static on the router and set the address in the host's config:

```nix
homelab.monitoring.address = "10.10.0.20";
```

Deploy `monitoring` after a host gets an address or a new one. A `hostname` field is dropped from what senders send:
only the router's syslog has one. Other labels, `job` among them, are the sender's own.

### Limits

VictoriaLogs' and VictoriaMetrics' caches may each take 25% of the VM's memory (`collector.memoryPercent`), the rest is
for their other work, Grafana, vmalert and the disk cache.

There's no disk-usage limit on purpose, so a flood can't push old data out. A full volume stops new data instead.
The `DiskFull` and `DiskFillingUp` alerts watch both volumes.

## Grafana

Open `https://monitoring.peacocks.me` (members of `monitoring_users`, the `monitoring` site in
`hosts/edge/ionos-de/services.nix`). The edge signs you in and names you in `X-Forwarded-User`. nginx on the VM
passes that name to Grafana only from the edge's address (`grafana.proxies`), and Grafana makes the user at the
first visit with the role `grafana.role` (Editor). Grafana has no login form and no admin user of its own.
From home, `http://10.100.0.11:9427/` gets no user: use the site.

| Folder | Dashboard | Shows | From |
|---|---|---|---|
| Homelab | Hosts | hosts that report or are silent, failed units, firing alerts, the fullest filesystems, hours since each backup, then CPU, memory, load, filesystems, network, disk I/O, uptime and SMART per host | `config/dashboards/hosts.json` |
| Homelab | Node Exporter Full | every node_exporter metric of one host, in detail | rfmoz/grafana-dashboards (grafana.com 1860), pinned in `grafana.nix` |
| Homelab | Logs | lines and errors per host, the noisiest units, the edge's clients, the lines themselves. Filter by host and LogsQL | `config/dashboards/logs.json` |
| Homelab | Incus | instances by project: top CPU, memory, disk and network users, then one instance in detail | Incus's source (`grafana/incus.json`), its Loki log panels left out (`grafana.nix`) |
| Homelab | Postgres Overview | one host's PostgreSQL: QPS, rows fetched and changed, connections, conflicts and deadlocks, cache hits, buffers | postgres_exporter's source (`postgres_mixin`), so it matches the exporter in nixpkgs |
| Homelab | NVIDIA GPU | the vGPU card: use, memory, temperature, power, clocks | nvidia_gpu_exporter's source (`docs/grafana`) |
| Homelab | Printers | each printer: Klipper's state, the print and its progress, hotend and bed temperatures, heater power, bytes lost on the link to the board, totals | `config/dashboards/printers.json` |
| Homelab | Router | up, uptime, DHCP leases, connections, traffic and errors per interface, CPU, health gauges | `config/dashboards/router.json` |
| Homelab | Edge traffic | every request through the edge: requests, clients, refused and failed per site, top clients, the most refused clients, failing and slowest paths, user agents, the 5xx lines. Filter by site and client | `config/dashboards/edge.json` |
| Homelab | MCP | tool calls per target, tool and client, failed calls by outcome, latency per route, rate-limited and refused clients, and the probe: each endpoint up, its tools, the probe's time and last run. The probe's own calls are left out of the use panels | `config/dashboards/mcp.json` |
| Homelab | LLM | Bifrost per virtual key: requests, tokens, cost (as the provider reports it) per key and model, refusals (402, 429), then upstream latency per model, provider errors and each provider key's health | `config/dashboards/llm.json` |
| Homelab | Sites | each https site: up, status, certificate days left, response time, and up over time | `config/dashboards/sites.json` |
| Monitoring | VictoriaMetrics - single-node, VictoriaMetrics - vmagent, VictoriaMetrics - vmalert, VictoriaLogs - single-node, ntfy App | the monitoring stack itself: ingestion, disk, slow queries, each host's scrapes and what it holds back, rule runs, ntfy's messages | the projects' own (`dashboards/`, ntfy's `examples/grafana-dashboard`), from the source of what runs. The first four find their `job` by upstream's version strings, which nixpkgs' builds don't have: `grafana.nix` names the job in their place |
| Ceph | Cluster, Cluster - Advanced, OSD Overview, OSD device details, Pools Overview, Pool Details, RBD Overview, RBD Details, Host Overview, Host Details | the cluster | Ceph's source, `monitoring/ceph-mixin` (`collector.ceph`) |

Grafana doesn't save changes over them. To change one of ours, edit it in Grafana, export it as JSON (Share,
Export) and replace the file. To move Node Exporter Full to a new revision, change `rev` and `hash` in
`grafana.nix`. Ceph's follow the Ceph in nixpkgs.

Each part has its own UI on the site too, behind the same sign-in:

| UI | Path | Shows |
|---|---|---|
| VictoriaLogs | `/select/vmui/` | log queries in LogsQL, the live tail |
| VictoriaMetrics (vmui) | `/metrics/vmui/` | queries, raw samples, cardinality, top and active queries, relabeling, and vmalert's rules and notifiers (Alerting) |
| vmalert | `/metrics/vmalert/` | each rule group, the alerts that fire and their last check |
| Alertmanager | `/alertmanager/` | alerts as Alertmanager groups them, silences: add, edit, expire |

The VictoriaMetrics paths pass only what its UI reads. Writes, imports, deletes, snapshots and `/internal/` get 403.
Alertmanager takes silences only from a user the front door signed in, never alerts.

Explore queries VictoriaMetrics in PromQL/[MetricsQL](https://docs.victoriametrics.com/victoriametrics/metricsql/)
and VictoriaLogs in [LogsQL](https://docs.victoriametrics.com/victorialogs/logsql/):

```
_HOSTNAME:ionos-de _SYSTEMD_UNIT:sshd.service                    # ssh on the edge
_HOSTNAME:auth _SYSTEMD_UNIT:kanidm.service error                  # Kanidm errors
SYSLOG_IDENTIFIER:nginx_access "/time/mcp"                         # MCP requests through the edge, with the client
SYSLOG_IDENTIFIER:nginx_access | unpack_json from _msg | filter status:401  # refused requests, as fields
_HOSTNAME:* | stats by (_HOSTNAME) count()                         # who's sending
hostname:MikroTik app_name:c2-hit                                  # the router: a client quarantined
```

```
node_systemd_unit_state{state="failed"} == 1                      # failed units, every host
1 - node_filesystem_avail_bytes / node_filesystem_size_bytes      # how full each filesystem is
lag(up{job="node"}[1d])                                            # seconds since each host last reported
```

## Alerts

`config/alerts.yml`, and with `collector.ceph` Ceph's own rules (`monitoring/ceph-mixin/prometheus_alerts.yml`:
health, mons, OSDs, PGs, pools, the mgr). Its groups for what the lab doesn't run (cephadm, CephFS, NVMe-oF, RBD
mirroring, the hardware module) and its `nodes` group (ours cover every host) are left out (`alerts.nix`). vmalert
checks them all at build. Grafana shows the rules and what fires (Alerting, Alert rules,
the VictoriaMetrics source) and the Hosts dashboard counts them.

| Alert | When |
|---|---|
| `Watchdog` | always. It is not an alert: Alertmanager sends it to the `heartbeat` topic every 5 minutes, and ntfy tells the phone when it stops ([ntfy README](../ntfy/README.md#watchdog)). Grafana and the Hosts dashboard leave it out |
| `HostNotReporting` | a host sent no metrics for 5 minutes (it fires for a week, then the host is out of the window). A host that never reported does not fire |
| `ExporterDown` | vmagent can't scrape an exporter on its host for 5 minutes (the router has `RouterUnreachable`) |
| `SystemdUnitFailed` | a unit failed: a service, a backup, an ACME renewal |
| `SystemdUnitRestarting` | systemd had to start a service again in three separate 10-minute windows within 6 hours, such as a journal upload that crashes. Consoles and CI runners are left out |
| `HostRebooted` | a host started in the last 10 minutes |
| `ClockSkew` | a clock is more than 0.5 s off, or not synchronised, for 15 minutes |
| `MemoryLow` | less than 5% of memory available for 15 minutes, on a host that runs no VMs |
| `HypervisorMemoryLow` | a hypervisor or the storage server has less than 10% of memory available for 5 minutes, ZFS' cache counted as available ([incus README](../incus/README.md#memory)) |
| `HypervisorMemoryCritical` | the same, less than 5% for a minute: next, the kernel stops a VM |
| `DiskFull` | a filesystem has less than 5% free |
| `DiskFillingUp` | a filesystem has less than 15% free and will be full in 3 days |
| `ZpoolNotOnline` | a zpool is degraded, faulted or offline |
| `ZpoolDiskErrors` | ZFS counted a read, write or checksum error on a disk of a pool, also while the pool is online. It fires until `zpool clear` |
| `SmartFailing`, `NvmeCriticalWarning` | a disk fails its SMART check or an NVMe disk reports a critical warning |
| `SmartUnreadable` | a disk that answered SMART in the last 30 days no longer does, for 15 minutes. A disk that never did, as behind some USB bridges, does not fire |
| `NvmeMediaErrors` | an NVMe disk counted new media errors in the last 7 days |
| `NvmeWornOut` | an NVMe disk has used 90% of its rated writes |
| `PostgresDown` | the exporter can't reach PostgreSQL for 5 minutes |
| `PostgresConnectionsHigh` | PostgreSQL uses more than 80% of `max_connections` for 15 minutes |
| `PostgresDeadlocks` | more than 5 deadlocks in a database in an hour |
| `PostgresExporterErrors` | the exporter fails to read some statistics for 15 minutes |
| `SiteDown` | a site fails its check for 5 minutes |
| `McpTargetDown` | the MCP probe finds an endpoint down 3 runs in a row (15 minutes) |
| `McpHubDown` | the hub's scope check of an `mcpAuth` site does not answer 401 for 10 minutes: every request to the site fails |
| `McpProbeStale` | the MCP probe last ran more than 15 minutes ago: timer off, unit failing or hung |
| `PrintFailed` | Klipper stopped, or the print ended with an error, within 15 minutes of printing |
| `PrintPaused` | a print is paused for 5 minutes, for example because the filament ran out |
| `BackupStale` | the nightly offsite backup last succeeded more than 36 hours ago |
| `BackupNever` | backups are on and none has succeeded for 36 hours |
| `BackupMaintenanceStale` | the weekly prune and check last succeeded more than 8 days ago |
| `SnapshotStale` | a running VM got no daily snapshot for 50 hours ([incus README](../incus/README.md#snapshots)) |
| `IncusPoolFilling`, `IncusPoolFull` | an Incus pool on ZFS is more than 80%, 90% full |
| `OOMKill` | the kernel killed a process for lack of memory in the last 10 minutes |
| `GpuHot` | the GPU is above 85 °C for 10 minutes |
| `RouterUnreachable` | the router gives no SNMP answer for 5 minutes |
| `RouterCpuHigh` | the router's CPU is above 80% for 15 minutes |
| `RouterInterfaceErrors` | a router interface has more than 1 error per second for 15 minutes |
| `HoneypotStopped`, `HoneypotUnreachable`, `HoneypotHostKeyChanged`, `HoneypotLogTampered`, `HoneypotDashboardUnreachable` | [contexthole README](../contexthole/README.md#alerts) |
| `AlertmanagerNotificationsFailing` | Alertmanager failed to send to ntfy in the last 15 minutes (it shows in Grafana, it can't reach the phone) |
| `VmalertRuleErrors` | vmalert failed to evaluate a rule in the last 15 minutes |
| `VmagentBacklog` | a host holds more than 512 MB of metrics it can't send, for 15 minutes (it drops them past 1 GB) |
| `CertificateExpiring` | a site's certificate ends in less than 14 days (ACME renews at 30, so renewals have failed) |

### To the phone

Alertmanager on the VM (`127.0.0.1:9093`, `config/alertmanager.yml`) sends what fires to the ntfy topic
`homelab.monitoring.alerts.ntfy`, ntfy on the edge ([ntfy README](../ntfy/README.md)).

| Item | Value |
|---|---|
| Grouping | one message per alert and host, 30 s after it fires |
| Repeat | every 12 hours while it fires |
| Resolved | a message when it stops |
| Account | `alertmanager`, password `ntfy-password` in `hosts/virtual/monitoring/secrets.yaml` |
| Way out | `10.0.0.1:443` only, router rule `labs: monitoring to ntfy` |

To silence an alert for a time, use Silences at `/alertmanager/` on the site, or on the VM:

```sh
amtool --alertmanager.url=http://127.0.0.1:9093/alertmanager silence add alertname=HostRebooted --duration=2h --comment=maintenance
```

Without `alerts.ntfy`, there is no Alertmanager and nothing goes out.

## Router (MikroTik)

On the router (Altirix/Mikrotik), by address: `labs: logs in` (the edge, mgmt, home and labs to `9428`),
`labs: mcp-sandbox ships logs` (ahead of `labs: mcp-sandbox opens nothing`) and `labs: home reads logs` (`9427`). The edge reads
through `nix-config: labs: edge to monitoring`, which `homelab-router apply` makes from the edge's `monitoring` and `mcp` sites (`9427` and `8119`),
with the name `monitoring.labs.internal` ([router README](../../networking/router/README.md)). Metrics use the same
ports, so the rules stay as they are. `labs: monitoring to ntfy` (`10.100.0.11` to
`10.0.0.1`, TCP `443`) and `nix-config: labs: monitoring to contexthole` (`9100`, from `homelab.dials`) are the VM's
ways out, both for alerts. Anyone on home can read every log (MCP calls'
arguments included) at `/select/`: narrow `labs: home reads logs` to the machines that need it if that's too wide.

### SNMP

`router.nix` runs snmp_exporter on the VM's loopback. It uses the modules `if_mib`, `system`, `hrDevice` and
`mikrotik` from snmp_exporter's own `snmp.yml`, and the auth `router` from `config/snmp-auth.yml`.

| Item | Value |
|---|---|
| Version | SNMPv3, `authPriv` |
| User | `monitoring` |
| Auth, privacy | SHA (SHA1), AES (AES-128) |
| Passwords | `snmp-auth-password`, `snmp-priv-password` in `hosts/virtual/monitoring/secrets.yaml`, 8 characters or more |
| Target | `homelab.monitoring.router.address`, default the labs gateway (`10.100.0.1`) |
| Way in | UDP `161` from `10.100.0.11` only, router rule `labs: monitoring polls router` |

On the router, with the same two passwords:

```
/snmp community add name=monitoring security=private authentication-protocol=SHA1 authentication-password=<auth> encryption-protocol=AES encryption-password=<priv> addresses=10.100.0.11/32 read-access=yes write-access=no
/snmp set enabled=yes
```

The rule is in Altirix/Mikrotik.

Remove or disable the `public` community if it is there (`/snmp community print`).

## Set up

1. Deploy the hypervisors so they pin `10.100.0.11` (the VM has no network until then), then install the VM
   ([hosts/README.md](../../../hosts/README.md#add-a-vm)). Add the router rules (Altirix/Mikrotik), then run
   `homelab-router apply` for the name `monitoring.labs.internal` and the edge's rule.
2. Give it two data volumes. Neither database starts without its volume:

   ```sh
   incus storage volume create ceph logs-data --type=block size=200GiB
   incus storage volume create ceph metrics-data --type=block size=50GiB
   incus config device add --project internal monitoring data disk pool=ceph source=logs-data
   incus config device add --project internal monitoring metrics disk pool=ceph source=metrics-data
   ssh admin@monitoring.labs.internal lsblk                      # the new, empty disks, e.g. sdb and sdc
   ssh admin@monitoring.labs.internal 'sudo mkfs.ext4 -L logs-data /dev/sdb && sudo mkfs.ext4 -L metrics-data /dev/sdc'
   ssh admin@monitoring.labs.internal 'sudo systemctl restart victorialogs victoriametrics'
   ```

3. Add the site's client secret (sso [Set up](../sso/README.md#set-up), step 3), point an A record for
   `monitoring.peacocks.me` at the VPS, deploy `auth` (it learns the site's callback) and `ionos-de`, then the other
   hosts. They start to send. A host deployed before the VM exists keeps its journal and up to 1 GB of metrics, and
   sends them once it can.
4. For alerts on the phone, set up ntfy ([ntfy README](../ntfy/README.md#set-up)). The VM's own secret,
   `ntfy-password`, is already in `hosts/virtual/monitoring/secrets.yaml`.
5. For the router's metrics, add `snmp-auth-password` and `snmp-priv-password` to
   `hosts/virtual/monitoring/secrets.yaml`, then the SNMP user and rule on the router ([SNMP](#snmp)).

   ```sh
   sops hosts/virtual/monitoring/secrets.yaml
   ```
