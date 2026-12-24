# MCP

`homelab.mcp.servers` runs MCP servers for agents, each as its own `mcp-<name>` unit and port. stdio servers
sit behind mcp-proxy: streamable HTTP on `http://<host>:<port>/mcp`, SSE on `/sse`. Nothing authenticates, so
the router decides who reaches which port (Altirix/Mikrotik), and only the edge's nginx (with tokens) puts the low-risk
ones on the internet (From outside). The VMs open every port they serve: a firewall on a VM is gone with root
on it, so none of what keeps them apart lives there. stdio servers share one process, and with it any state,
between clients. They run on labs, split by what a compromise of one gives away (Where servers run).

What nixpkgs lacks or has too old (KiCad master, KiCad MCP Pro, KiCadRoutingTools, REA and its Ghidra, the npm
servers, fdfdb) is built in [Altirix/nix-packages](https://github.com/Altirix/nix-packages), which caches it, and
reaches the modules as `homelabPackages` (`modules/packages.nix`). The `nix-packages <dir>/<file>` paths below are
files there.

## Where servers run

A VM is the boundary: servers on one share its egress, its root and whatever its other servers hold.

| VM | Address | Servers | Why there |
|----|---------|---------|-----------|
| `hosts/virtual/mcp` | `10.100.1.11` | nixos, context7, time, memory, fdfdb, paperless, jlcpcb, digikey, router, KiCad projects | hold tokens or data (paperless' and DigiKey's keys, memory's graph, the projects, the router's export), only talk to known APIs |
| `hosts/virtual/mcp-web` | `10.100.1.13` | fetch, searxng, playwright-chromium, playwright-firefox | read any page an agent names, the playwrights run its code: nothing there to steal |
| `hosts/virtual/monitoring` | `10.100.0.11` | victorialogs | next to the logs it reads: from another VM it would need a rule that opens every log to all of that VM |
| `hosts/virtual/rea` | `10.100.1.12` | rea | runs the binaries it analyses, no egress, reset from a snapshot (rea) |

A new server goes on `mcp-web` if it reads arbitrary URLs or runs untrusted content, on `mcp` otherwise, on a VM of
its own if it runs what it's given. Both pass through the router's `labs: nothing private`. On its own VM a server
reaches nothing either (`config/egress.nft`): not another server (past the edge's token check, a KiCad project's
server would get another's), a browser's display or view, or anything else listening there, bar a backend of its own
it names in `localPorts` (searxng's SearXNG, victorialogs' query port). Servers only connect to other hosts, and to their own processes over
loopback on the ports the kernel hands out (32768-60999, pinned; Playwright reaches the browser it launched that way),
where nothing listens for good.

Presets in `servers/` only need enabling in the host, anything else is added directly:

```nix
homelab.mcp.servers.sequential-thinking = {
  enable = true;
  command = lib.getExe pkgs.mcp-server-sequential-thinking;
  port = 8100;
};
```

Add it to a client:

```sh
claude mcp add --transport http sequential-thinking http://<host>:8100/mcp
```

`nix build .#checks.x86_64-linux.mcp` boots the servers `hosts/virtual/mcp` and `mcp-web` enable in a VM and calls each from
a client over the network, see `tests/mcp.nix`.

## Router (MikroTik)

Everything that keeps the MCP VMs apart is on the router, so it holds with root lost on either VM. The
hypervisors pin each VM to its address (`security.ipv4_filtering`, networking/README.md), so the router's
`src-address` matches can't be spoofed from labs. Never give `mcp`, `mcp-web` or `rea` the `labs-mesh` profile:
VXLAN goes VM to VM past the router.

Who gets in, and what they open, is on the router. `homelab-router apply` makes the three edge rules from what
each VM publishes ([modules/networking/router/README.md](../../networking/router/README.md)): `nix-config: labs: edge to mcp` (the public
servers' ports, `public = true`, From outside), `nix-config: labs: edge to mcp-web`, `nix-config: labs: edge to rea` (victorialogs' port goes into
`nix-config: labs: edge to monitoring`). The rest is in Altirix/Mikrotik: `labs: tunnel to agents, nothing else`
(no other tunnel peer reaches either VM), `labs: rea opens nothing` (not the router, labs, home or out the
tunnel) and `labs: nothing private` (mcp and mcp-web reach the internet, for context7, nixos, fetch, searxng and the playwrights,
but never home, mgmt, labs or the edge's tunnel address). ssh from home still reaches them for deploys (`labs: home ssh, rdp`).

Agents on the LAN that should reach the servers directly (every port, the playwrights and their views included),
one per machine, just above `labs: only home and tunnel in`:

```routeros
/ip firewall filter
add chain=forward action=accept connection-state=new src-address=<agent> dst-address=10.100.1.11 protocol=tcp dst-port=8100-8199,9200-9299 comment="labs: agents to mcp" place-before=[find comment="labs: only home and tunnel in"]
add chain=forward action=accept connection-state=new src-address=<agent> dst-address=10.100.1.13 protocol=tcp dst-port=8100-8199 comment="labs: agents to mcp-web" place-before=[find comment="labs: only home and tunnel in"]
add chain=forward action=accept connection-state=new src-address=<agent> dst-address=10.100.1.12 protocol=tcp dst-port=8101 comment="labs: agents to rea" place-before=[find comment="labs: only home and tunnel in"]
```

The `mcp` VM uses `1.1.1.1` for DNS, so it needs nothing from the router itself but time. Every labs NIC drops
IPv6 today (`ipv6_filtering`, no pinned v6 address); if labs ever carries IPv6, the same holds for v6 or a VM with
root egresses over it:

```routeros
/ipv6 firewall filter
add chain=forward action=drop connection-state=new src-address=<rea v6> comment="labs: rea opens nothing (v6)" place-before=0
add chain=input action=drop connection-state=new src-address=<rea v6> comment="labs: rea opens nothing (v6)" place-before=0
```

Check with `/ip firewall filter print stats where comment~"mcp|rea"`: the edge's 502s with
`labs: edge only to its sites` counting mean a port missing from `nix-config: labs: edge to mcp`. If the router
ever masquerades into labs, the edge arrives as `10.100.0.1` instead of `10.0.0.1` and every edge rule misses.

## From outside

The servers marked `public` (nixos, context7, time, memory, fdfdb, paperless, jlcpcb, digikey, router, the KiCad projects on `mcp`; fetch,
searxng and the playwrights on `mcp-web`) are published (`homelab.publish`), and the edge's `mcp` site
(`hosts/edge/ionos-de/services.nix`, `from = [ "mcp" "mcp-web" "rea" ]`)
serves them, and victorialogs on the monitoring VM, which the site names itself, at `https://mcp.peacocks.me/<server>/mcp`, proxied over the tunnel (streamable
HTTP only, SSE is deprecated). A server's `edgeDeny` tools are refused there and left out of its tool list
(agentgateway): the playwrights' reach past the browser, Node in the server (`browser_run_code`), files off the VM
(`browser_file_upload`) and downloads into it (`browser_install`). Their views are a site of their own behind
Kanidm (Solving a challenge). Every
request needs `Authorization: Bearer <token>`, one token per client in `hosts/edge/ionos-de/secrets.yaml` so each
can be revoked, and the access log (the journal's `nginx_access`, on to the monitoring VM) names the client. OAuth
sign-in through Kanidm (`modules/services/sso`) is ready to replace the tokens later (`oauth` in place of `tokens` on
the site, its `mcp` and `mcp-cli` clients already exist), MCP doesn't use it yet. The router only lets the edge's tunnel
address `10.0.0.1` in on the exposed servers' ports (`nix-config: labs: edge to mcp`), so a compromised edge still
doesn't reach the others. Never add a wireguard forward to `10.100.1.11`, `.12` or `.13`: forwards arrive from
`10.0.0.1` too and would skip the token. Exposing another server takes both: `public = true` on it, and
`homelab-router apply`, which adds its port to its VM's `nix-config: labs: edge to` rule.

REA is also routed, `https://mcp.peacocks.me/rea/` → its own VM's nginx `10.100.1.12:8101`, on the same
token. It runs code a caller hands it but reaches nothing (no secrets, the router drops what it opens,
snapshot reset), so a leaked token lands in a dead-end sandbox. That rests on `labs: rea opens nothing`
being live, and covering IPv6 too if labs carries it.

Each client reaches only the endpoints of its profiles (`profiles` on the site: `web`, `hw`, `rea`, `docs` and `logs`,
[web/README.md](../web/README.md), Profiles). Others answer 403, at nginx and at agentgateway. `cloud` has all
five. To add a client, see [web/README.md](../web/README.md), Add a client.

Set it up: point an A record for `mcp.peacocks.me` at the VPS (ACME needs it before the first deploy), add a
token per client named in the site's `tokens` (`openssl rand -hex 32`), add the router rules (Altirix/Mikrotik), deploy `mcp`, then
`ionos-de`. ionos-de doesn't build with the tokens missing.

```sh
sops hosts/edge/ionos-de/secrets.yaml   # mcp-token-cloud: <hex>
```

Revoke one by removing it from the site's `tokens` and from `hosts/edge/ionos-de/secrets.yaml`, rotate one by
editing the secret alone (nginx reloads on deploy). Check from anywhere:

```sh
curl -i https://mcp.peacocks.me/time/mcp -H "Authorization: Bearer $MCP_TOKEN" \
  -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"0"}}}'
```

Claude Code on a laptop, per server:

```sh
claude mcp add --transport http time https://mcp.peacocks.me/time/mcp --header "Authorization: Bearer $MCP_TOKEN"
```

Or in a repo's `.mcp.json`, reading the token from the environment when Claude Code starts. This repo's own
`.mcp.json` leaves out the `headers`, for cloud sessions (below). It lists every endpoint the edge publishes and is
generated (`mcp-json.nix`): after adding or removing a server or project, run
`nix build .#mcp-json && install -m 644 result .mcp.json`. The lint check fails until you do.

```json
{
  "mcpServers": {
    "nixos": {
      "type": "http",
      "url": "https://mcp.peacocks.me/nixos/mcp",
      "headers": { "Authorization": "Bearer ${MCP_TOKEN}" }
    },
    "time": {
      "type": "http",
      "url": "https://mcp.peacocks.me/time/mcp",
      "headers": { "Authorization": "Bearer ${MCP_TOKEN}" }
    }
  }
}
```

Claude Code cloud sessions read the same `.mcp.json` from the repo they run in. In the cloud environment's
settings, allow `mcp.peacocks.me` under Network access (Allowed domains, or Full), and add the `cloud` token
as a network secret for `mcp.peacocks.me` so the agent proxy adds `Authorization: Bearer <token>` outside the VM
and the token never reaches the session. Leave out the `headers` then. That the proxy injects it for MCP traffic
isn't documented, so check after deploy that requests show up as `cloud` in ionos-de's access log
(`journalctl -t nginx_access`). If they arrive as 401, set `MCP_TOKEN` as an environment variable of the environment instead and keep
the `headers` (the session can then read the token).

## Usage

Four views, all in VictoriaLogs (`modules/services/monitoring`), in Grafana's Explore or the Logs dashboard:

- **Every client, per request**: the edge's access log (`SYSLOG_IDENTIFIER:nginx_access`) has the client, path,
  status and duration of each request through `mcp.peacocks.me`.
- **Every client, per tool call**: `mcp.peacocks.me` is audited (`audit = true` in
  `hosts/edge/ionos-de/services.nix`): its MCP endpoints go through agentgateway on the edge, which understands
  MCP. Each call goes to the monitoring VM over OTLP with the tool (`mcp.tool.name`, `mcp.tool.target` the server), its
  arguments and result (`mcp.arguments`, `mcp.result`, `mcp.error`) and the client (`web.user`, from the token);
  a shorter line without arguments and results goes to the edge's journal (`_SYSTEMD_UNIT:agentgateway.service`).
  Arguments and results can hold whatever the tools were given or fetched, the monitoring VM keeps them for its
  retention. REA's uploads and shared files aren't MCP and pass straight through.

  ```
  mcp.tool.name:* | fields _time, web.user, mcp.tool.target, mcp.tool.name, mcp.arguments, mcp.result
  mcp.tool.name:* | stats by (web.user, mcp.tool.target, mcp.tool.name) count()
  mcp.error:* | fields _time, mcp.tool.target, mcp.tool.name, mcp.error
  ```

- **Where servers reach out to**: the `mcp` VM logs each server's first TCP or UDP connection to every address and
  port, then none to that one for an hour (each runs as its own `mcp-<name>` user), kernel lines like
  `mcp-egress fetch: ... DST=1.2.3.4 ... DPT=443`. Addresses only, the name it looked up isn't there.

  ```
  _HOSTNAME:mcp "mcp-egress" | extract "mcp-egress <server>: " | extract "DST=<dst> " | extract "DPT=<port> " | stats by (server, dst, port) count()
  ```

- **Claude Code, per tool call**: Claude Code's own OpenTelemetry export has a `claude_code.tool_result` event for
  every tool it calls, MCP or not, with the tool, its MCP server, success, error and duration, and with
  `OTEL_LOG_TOOL_DETAILS=1` its parameters (which can hold secrets). VictoriaLogs takes OTLP directly, its metrics
  (sessions, tokens, cost, lines changed) go to VictoriaMetrics on the same port. In
  `~/.claude/settings.json` on each machine that should report (one that reaches the monitoring VM, `labs: logs in`), not
  this repo's `.claude/settings.json`, which cloud sessions also read and couldn't send from:

  ```json
  {
    "env": {
      "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
      "OTEL_LOGS_EXPORTER": "otlp",
      "OTEL_EXPORTER_OTLP_PROTOCOL": "http/protobuf",
      "OTEL_EXPORTER_OTLP_LOGS_ENDPOINT": "http://10.100.0.11:9428/insert/opentelemetry/v1/logs",
      "OTEL_METRICS_EXPORTER": "otlp",
      "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT": "http://10.100.0.11:9428/opentelemetry/v1/metrics",
      "OTEL_LOG_TOOL_DETAILS": "1"
    }
  }
  ```

  ```
  claude_code.tool_result mcp_server_name:* | stats by (mcp_server_name, mcp_tool_name, success) count()
  claude_code.tool_result success:false | fields _time, mcp_tool_name, error, tool_parameters
  ```

Claude's connectors (claude.ai, the apps) only show up in the access log and agentgateway's, they export nothing.

Up or down: every 5 minutes the edge lists the tools of each endpoint of `mcp.peacocks.me` through agentgateway
(`mcp_probe_up`, `mcp_probe_tools`, `mcp_probe_seconds`; [web/README.md](../web/README.md), Probe).

## Logs: victorialogs (8119)

VictoriaMetrics' [mcp-victorialogs](https://github.com/VictoriaMetrics/mcp-victorialogs)
(`servers/victorialogs.nix`), on the monitoring VM beside the logs, at `https://mcp.peacocks.me/victorialogs/mcp`.

| Tools | For |
|---|---|
| `query` | log lines for a LogsQL query and a time range |
| `hits`, `stats_query`, `stats_query_range`, `facets` | counts and statistics, over time or per field |
| `streams`, `stream_ids`, `stream_field_names`, `stream_field_values`, `field_names`, `field_values` | what there is to filter by |
| `documentation` | a search of VictoriaLogs' docs, built in |

It only reads: it asks the VM's query port (`9427`), which passes `/select/` alone, and reaches nothing else there.
An answer over 2 MiB is an error, narrow the query.

It reads every log, other clients' tool calls with their arguments and results among them (Usage), such as text of
Paperless documents. So it has a profile of its own, `logs`: give it only to a client that may see all of that. Log
lines also hold text from outside (a request's path and user agent, a page a tool fetched), which its instructions
tell the agent to treat as data.

## Parts: jlcpcb (8116), digikey (8117)

Distributors' sites are the hardest to browse (Akamai, Cloudflare), their data isn't: parts come from catalogs and
APIs, never pages. Both are on `mcp` and public, cloud sessions included.

**jlcpcb** (`servers/jlcpcb.nix`, [jlcpcb-mcp](https://github.com/Eyalm321/jlcpcb-mcp)): parametric search
(resistance, capacitance, voltage, package, Basic only, minimum stock) over a local SQLite catalog of every JLC part,
built from [yaqwsx/jlcparts](https://github.com/yaqwsx/jlcparts), with live LCSC retail stock, price breaks and
datasheet per query from LCSC's API. No account. JLC assembly stock (what counts for PCBA) is the catalog's, rebuilt
daily around 04:20 by `mcp-jlcpcb-catalog` in `/var/lib/mcp-jlcpcb/build`, then renamed over
`/var/lib/mcp-jlcpcb/catalog` and the server restarted; until the first build finishes (a few minutes after the first
boot) the server has no catalog. Its JLCPCB Open API, PCB and 3D-printing tools, order placing among them, are only
listed with API credentials, which it isn't given, and its `jlcpcb_refresh_database` never: it deletes the catalog in
use to rebuild it, for minutes (`nix-packages mcp/jlcpcb-mcp-tools.patch`).

```sh
systemctl start mcp-jlcpcb-catalog   # rebuild now
cat /var/lib/mcp-jlcpcb/catalog/version.txt
```

**digikey** (`servers/digikey.nix`, [digikey-mcp](https://github.com/darkdragonsastro/digikey-mcp)): DigiKey's
Product Information v4 API, search, details, quantity pricing, substitutes and media, priced on the UK site in GBP
(`homelab.mcp.digikey.site`, `currency`). Its client credentials (2-legged) reach no orders or account. Make an app on
[developer.digikey.com](https://developer.digikey.com) (Production, Product Information v4) and put its Client ID and
Secret in the host's secrets, then turn it on in `hosts/virtual/mcp/default.nix` (`digikey.enable = true`). The host
doesn't build with it on and them missing.

```sh
sops hosts/virtual/mcp/secrets.yaml   # digikey-client-id: <id>, digikey-client-secret: <secret>
```

## Web: searxng (8113), playwright-chromium (8108), playwright-firefox (8112)

On `mcp-web`, an agent goes from cheapest to heaviest:

1. **searxng** searches. Its own SearXNG on loopback (`homelab.mcp.searxng.port`, 8888) asks Google, Bing, Brave, Qwant, Mojeek
   and the rest from this VM and merges them, so an engine that rate-limits doesn't fail the search. Pick engines
   with `engines` or a bang in the query (`!go`, `!bi`, `!br`, `!qw`): Bing, Mojeek, Qwant, Google and Brave are on,
   DuckDuckGo and Startpage off, they answer it with CAPTCHAs (`servers/searxng.nix`). Its `web_url_read` reads a page, private
   addresses refused. Public, so cloud sessions search through it too.
2. **fetch** reads plain pages.
3. **playwright-chromium**, then **playwright-firefox**, for pages that need JavaScript or turn fetch away. A site that
   challenges one browser often lets the other through.
4. A challenge neither passes (a captcha, Turnstile) is for a person, below.

Datasheets: Chromium shows a PDF in its viewer, text and drawings alike, and gets past sites that refuse plain fetches
(LCSC answers fetch 403). `browser_take_screenshot` returns the screen to the agent as an image, so pinouts, package
dimensions and land patterns are read off a screenshot. The viewer takes `#page=N&zoom=200` on the URL, page N at
200%, rather than scrolling to it. Firefox downloads a PDF instead of showing it. What a browser downloads or saves
lands in `/var/lib/mcp-playwright-<browser>/output/`, its own (0750), kept 7 days.

Each browser server runs one headed browser (`servers/playwright.nix`), `--isolated`: every agent connected gets a
context of its own, so many share it without seeing each other's tabs or cookies. Headed on a display of its own
(Xvnc, `mcp-playwright-<browser>-display`, `homelab.mcp.playwright.<browser>.display`), with real fonts and
`config/playwright-<browser>.json` taking off what marks a driven browser (Chromium's automation switches), and
`config/playwright-firefox-init.js` Firefox's `navigator.webdriver`, which no pref turns off under Playwright. That makes them harder to tell from a person, not
impossible: vendors that look for the driver's protocol still can.

### Solving a challenge

Each display is a web page, noVNC (`mcp-playwright-<browser>-view`, `homelab.mcp.playwright.<browser>.viewPort`):

| Browser | Server | View |
|---------|--------|------|
| Chromium | `http://10.100.1.13:8108/mcp` | `http://10.100.1.13:8114/` |
| Firefox | `http://10.100.1.13:8112/mcp` | `http://10.100.1.13:8115/` |

From outside, they're `https://browser.peacocks.me/chromium/` and `/firefox/`, signed in through Kanidm (the edge's
`browser` site, `sso`), since the view drives the browser with no password of its own; `https://browser.peacocks.me/`
links to both. A view's index opens noVNC connected (`config/novnc-index.html`), its WebSocket beside it.

The agent stops at the challenge and hands over the view's link and its page's title. Every agent's window is on the
same display: IceWM (`mcp-playwright-<browser>-wm`, `config/icewm`) gives each a title bar and a taskbar button with
its page title, click the agent's to bring it to the front. Solve it there and tell the agent to carry on, the
clearance stays in its context. IceWM has nothing to start (no menus, programs or keys) and runs as the display's
user, out of the browser's reach. The router
lets agents on the LAN (`labs: agents to mcp-web`) and the edge (`nix-config: labs: edge to mcp-web`) at the servers and views,
nothing else. The display and view run as their own user, not the browser's: code an agent runs in a browser reaches
neither its view, VNC or X's abstract socket, nor the other browser's (`config/egress.nft`, Xvnc's `-nolisten local`).

Cloud sessions and claude.ai get them through `mcp.peacocks.me` (this repo's `.mcp.json`), without the `edgeDeny`
tools. Claude Code on a LAN machine can reach them directly, with every tool, at the user scope:

```sh
claude mcp add --scope user --transport http playwright-chromium http://10.100.1.13:8108/mcp
claude mcp add --scope user --transport http playwright-firefox http://10.100.1.13:8112/mcp
```

The views site needs its Kanidm client's secret (`ionos-de-browser` in `secrets/sso.yaml`, modules/services/sso/README.md)
and an A record for `browser.peacocks.me` before the edge's first deploy with it; deploy `auth`, then `ionos-de`.

And the order above for the agent, in `~/.claude/CLAUDE.md`:

```md
## Web access
1. For parts, use jlcpcb (JLC/LCSC) and digikey before any website.
2. Search with searxng; add a bang (!go, !bi, !br, !qw) to target one engine.
3. Open results with fetch. Read a datasheet in playwright-chromium's PDF viewer, which also gets past sites that
   refuse fetch (LCSC answers 403): go to <pdf url>#page=N&zoom=200 for page N at 200%, and take a screenshot to
   see a pinout, package drawing or land pattern.
4. If the page is empty, needs JavaScript or is blocked, use playwright-chromium.
5. If it's challenged, try playwright-firefox.
6. If both are challenged, stop, give me the view link for that browser (https://browser.peacocks.me/chromium/ or
   /firefox/) and the page's title, and wait.
```

## rea (8101)

Decompiles with Ghidra, reads APKs with JADX, runs samples and unpacks firmware. It only runs on
`hosts/virtual/rea` (`10.100.1.12`): each project in `homelab.mcp.rea.projects` has a supergateway of its
own (`rea@<project>.service`, `config/rea-gateway.json`), which starts a REA for each MCP session, so agents never
close or replace each other's target; a session idle for 30 minutes ends, and its REA with it. nginx on 8101
(`homelab.mcp.rea.port`, `config/rea-nginx.conf`, reached through the router's `nix-config: labs: edge to rea`) is
the only way in, the gateways (each project's port in `homelab.mcp.rea.projects`, 8200 up) only listen on loopback:

```
https://mcp.peacocks.me/rea/<project>/mcp       the project's server
https://mcp.peacocks.me/rea/<project>/samples/  its uploads, /var/lib/rea/<project>/samples on the VM
https://mcp.peacocks.me/rea/<project>/shared/   what its sessions share, read-only, /var/lib/rea/<project>/shared
```

A repo's `.mcp.json` points at its project:

```json
{ "mcpServers": { "rea": { "type": "http", "url": "https://mcp.peacocks.me/rea/<project>/mcp" } } }
```

`sm2262` (8203) is the SM2262 controller's. `scratch` (8202) is any agent's, for a one-off sample that needs no project of its own: everything in it is shared
with every agent using it, so nothing there should be private. This repo's `.mcp.json` has it as `rea-scratch`, and `rea-scratch-cli` for its `cli/mcp`.

Adding a project is a line in `hosts/virtual/rea` and a deploy, the edge needs nothing. Each session takes
about 1.5 times Ghidra's heap (`homelab.mcp.rea.ghidraHeap`, 1G here) once it has a target open, and all of them
together, every project's, at most `homelab.mcp.rea.memoryMax` (75% of the VM, `rea.slice`): past that the kernel ends a session, not the VM.
There's no cap on sessions, so size the VM's `limits.memory` for what runs at once.

REA's tools take paths on the VM, so samples are uploaded first and opened by that path:

```sh
curl -T sample.apk https://mcp.peacocks.me/rea/<project>/samples/sample.apk
curl https://mcp.peacocks.me/rea/<project>/samples/                           # list
curl -X DELETE https://mcp.peacocks.me/rea/<project>/samples/sample.apk
```

From a cloud session the agent proxy adds the token. Uploads are up to 1G, one level (no subdirectories), land
`0644`, and the server only reads them.

### Projects and sharing

Projects are isolated from each other: each runs as its own user (`rea-<project>`) and sees only its own
directory, so a sample one project runs can't read or change another's files, nor reach its processes. That's
against samples, not agents: every client's token opens every project's URLs, so keep apart there by client, not
by project. The VM is still a disposable sandbox, what matters lives in the projects' repos.
Each project's sessions pass work along through its shared directory:

```
/var/lib/rea/<project>/
  samples/<name>                         uploads, read-only to REA
  shared/evidence/<branch>__<agent>.json export_evidence_bundle, import_evidence_bundle
  scratch/<agent>/<new dir>              extract_firmware output_directory, executable copies (REA's cwd)
  home/                                  REA's HOME
```

Agents on the same branch import each other's evidence, a different branch starts its own. REA only writes into
existing directories, so the names stay flat (`/` in a branch becomes `-`), and writes them `0600`, so
`rea-shared@<project>.path` makes them group-readable for nginx a moment after they land.

Bundles carry findings as evidence records, not a Ghidra database: importing one doesn't rename anything in the
importing session's binary, and REA's snapshots are the same records (no Ghidra analysis in them), so every
session pays Ghidra's analysis (~90 s for a 1 MB firmware) on its first query. Names and comments that should
outlive a session go in the project's repo (address, name, why) and are re-applied with `set_addresses_names` and
`annotate_native_function`; `set_comment` is Hopper only. Nothing in a session survives it ending (DELETE, 30 idle minutes, a reset) except what it exported, so agents
export after every finding worth keeping. To keep a bundle beyond the VM (in the project's repo, say), download
it, and upload it as a sample to import it again:

```sh
curl -fsS https://mcp.peacocks.me/rea/<project>/shared/evidence/                  # list
curl -fsSO https://mcp.peacocks.me/rea/<project>/shared/evidence/main__agent-1.json
curl -fsS -T main__agent-1.json https://mcp.peacocks.me/rea/<project>/samples/main__agent-1.json
```

### Thumb firmware: Ghidra headless

REA's raw loader and its seeds (`REA_GHIDRA_SEED_FILE`) decode everything as ARM: its own notes list Thumb-only and
Cortex-M as unsupported, so Thumb code (most ARM firmware since Cortex-M and -R) comes out as bad instructions. With
`dynamic`, an agent runs Ghidra itself through `capture_process_scenario`, the rea VM's copy at fixed paths:

| Path | What |
|---|---|
| `/etc/rea/ghidra/support/analyzeHeadless` | Ghidra (REA's own, 12.x) |
| `/etc/rea/jdk` | its `JAVA_HOME` |
| `/etc/rea/ghidra-scripts/ReaThumbSeeds.java` | before analysis: `address [name]` lines (low bit set or not) become Thumb functions (`TMode=1`, disassembled, created); `--all` makes the whole image Thumb |
| `/etc/rea/ghidra-scripts/ReaExportDecompiled.java` | after analysis: every function's C into one file |

Upload the image and a seeds file, then, with `capture_process_scenario`:

```json
{
  "executable": "/etc/rea/ghidra/support/analyzeHeadless",
  "arguments": [
    "/var/lib/rea/sm2262/scratch/<agent>", "isp", "-import", "/var/lib/rea/sm2262/samples/isp.bin",
    "-loader", "BinaryLoader", "-loader-baseAddr", "0x0", "-processor", "ARM:LE:32:v7",
    "-scriptPath", "/etc/rea/ghidra-scripts",
    "-preScript", "ReaThumbSeeds.java", "/var/lib/rea/sm2262/samples/isp-seeds.txt",
    "-postScript", "ReaExportDecompiled.java", "/var/lib/rea/sm2262/shared/ghidra/isp.c",
    "-deleteProject"
  ],
  "environment": { "JAVA_HOME": "/etc/rea/jdk" },
  "timeout_ms": 1800000,
  "idle_timeout_ms": 600000
}
```

The C is then `https://mcp.peacocks.me/rea/<project>/shared/ghidra/isp.c`. `ARM:LE:32:v7` takes both ARM and
Thumb (Cortex-R, A); `ARM:LE:32:Cortex` is Thumb-only (Cortex-M). The run shares the session's memory cap
(`memoryMax`) with REA's own Ghidra, and nothing from it reaches REA's session: it's a separate import.

### Dynamic analysis

`homelab.mcp.rea.dynamic = true` builds REA in full: `capture_process_scenario` runs the command it's given
under a PTY, `capture_browser_scenario` drives Chromium (`executable_path` `/etc/rea/chromium`, Playwright's own
build). Both work under the unit's sandbox as it is, nothing is relaxed. Samples run as `rea` and see what it
sees: the store, world-readable `/etc` and `/var/lib/rea`. Uploads aren't executable, copy one into scratch first
(`capture_process_scenario` with `install -m755 /var/lib/rea/<project>/samples/<name>
/var/lib/rea/<project>/scratch/<agent>/<name>`). rizin (`execute_rizin_command`, ESIL
emulation, debug sessions) and objdump are there; gdb, Frida and adb aren't on PATH, so their tools still fail, and binaries built for other distributions need their own
loader (no nix-ld), Electron apps included. `homelab.mcp.rea.firmware = true` adds binwalk and unblob (26.6, the
release REA takes) so `inspect_firmware_regions` and `extract_firmware` work; they parse untrusted blobs with
their own extractors, which is why they stay on this VM.

The VM serves nothing else (asserted), holds no secrets (it isn't a sops recipient) and is contained:

- **Who connects**: the router, `nix-config: labs: edge to rea` (and `labs: agents to rea` per LAN agent).

- **Egress**: the router's `labs: rea opens nothing` drops every connection the VM opens but its journal's to the
  monitoring VM's insert port (`labs: rea ships logs`), so samples can't phone home or scan labs, and browser scenarios only load `http://127.0.0.1` pages. Nothing on the VM
  enforces it, so root there changes nothing. It has no DNS or NTP either, and deploys push the closure (no
  `--use-substitutes`).

- **Data**: `/var/lib/rea` is the `rea-data` volume, which the instance snapshot doesn't include. REA and nginx
  won't start without it. Create it once:

  ```sh
  incus storage volume create ceph rea-data --type=block size=100GiB
  incus config device add rea data disk pool=ceph source=rea-data
  ssh admin@rea.labs.internal lsblk                           # the new, empty disk, e.g. sdb
  ssh admin@rea.labs.internal 'sudo mkfs.ext4 -L rea-data /dev/sdb'
  ```

- **Reset**: snapshot the VM stopped once installed (and again after each deploy), roll its root back when no
  session is running. It restarts every session, the volume (and whatever samples wrote to it) stays:

  ```sh
  incus stop rea && incus snapshot create rea clean --reuse && incus start rea
  incus snapshot restore rea clean
  ```

## KiCad (9200-9299)

`homelab.mcp.kicad` (`servers/kicad.nix`) gives each project in `projects` a git repo in `/var/lib/kicad/<project>`
and its own KiCad MCP Pro server, at `https://mcp.peacocks.me/kicad/<project>/mcp`, confined to that repo. Agents on
different projects never share a server or files; agents on the same one share both, so give each line of work its
own project. ERC/DRC, BOM and exports run through `kicad-cli`. A commit takes everything under the project but what
`config/kicad-gitignore` leaves out (KiCad's lock files, view settings, caches and backups, the server's reports). In `write` mode (the default) the `builder` tool set
creates projects, edits schematics and boards and commits (`vcs_commit_checkpoint`); `readonly` keeps agents to
inspecting, checking and exporting. Its outputs still need your review before fabrication.

Boards are edited live through KiCad itself, headless: each project has a `kicad-api-<project>` service running
`kicad-cli api-server`, KiCad's API without a GUI, sandboxed to the project's repo like its server. An agent picks
the board with `kicad_set_project` (`pcb_file`), works on it (placing, routing, zones, `pcb_save`), commits, then
selects the next board in the same project: the one before is saved and closed. A board whose file changed on disk
since KiCad opened it (the sync brought in a commit) is never saved over: it's opened again, or closed unsaved when
the agent moves on, and its unsaved live edits go with it (so do they after the server restarts). Selecting a board
that doesn't exist is an error, boards are generated or created first. A project has one selected board, shared by
every agent on it: two agents editing different boards at once take it from each other.

Routing (`mode = "experimental"` on `mcp`, KiCad MCP Pro keeps it behind that) is KiCadRoutingTools
(`nix-packages kicad/kicad-routing-tools.nix`, built from source, its Rust router too), in place of FreeRouting,
which on a board that already had copper never finished a pass. Its scripts work on files: `route_krt_start` saves the open board,
copies it with its `.kicad_pro` and `.kicad_dru` into `.kicad-mcp/krt/` and runs one there in the background
(`autoroute.py` for the whole chain, or step by step: `route_planes.py`, the fan-outs, `route_diff.py`, `route.py`
with its length and time matching), returning straight away, or with the output when it ends within
`wait_seconds` (`--help`, the checks). `route_krt_status` reports its steps so far, then the result; agents check
it every 5-10 minutes. `route_krt_apply` makes a board it wrote the project's board, which KiCad reloads: live edits
made since the copy are lost, so agents leave the board alone meanwhile. `route_krt_docs` has its documentation and
routing skills (`skills/plan-pcb-routing`). It routes to the fab limits in the project's rules: autoroute.py reads
the `.kicad_pro` and `.kicad_dru`, and where they disagree it goes by the `.kicad_dru` and says so (on the PalmRemote
core board, 0.1 mm tracks and 0.45 mm vias, which KiCad's DRC then flags against the project's 0.2 and 0.5), so keep
the two the same; the other scripts take the limits as options (`nix-packages kicad/kicad-mcp-pro-krt.patch`).
`route_differential_pair`, `route_tune_length` and `tune_diff_pair_length` don't draw: they write the width, gap, skew and length targets into the project's design
rules (`<project>.kicad_dru`, committed with it) and report the lengths as they are, DRC checks them. Every edit
goes straight to the file, there's no undo on the server: commit before anything big, `git revert` is the undo.

Agents also get the project as they would on a PC (`nix-packages kicad/kicad-mcp-pro-workspace.patch`), so they aren't
limited to what the tools above return: `file_list`, `file_read`, `file_search` (git grep), `file_write` and
`file_edit` anywhere in its repo but its `.git` (binary files as base64, up to 8 MB; images read back as
images); `shell_run`, a bash in the repo as its server, with kicad-cli, git
(pushes still go through the gate), Python with numpy, scipy, shapely and Pillow, and KiCadRoutingTools in `$KRT`
(what runs past `wait_seconds` goes on as a job: `shell_status`, `shell_cancel`); `kicad_ipc`, any request of
KiCad's own API as JSON on the open board (no command lists them); and the board as images: `pcb_render_png` (any layers, inner ones too, or
sets: `top`, `bottom`, `copper`, `inner`, one image per layer with `each_layer`, zones filled for the image),
`pcb_render_visual_diff` (two versions, removed in red, added in green) and `pcb_render_3d` (with the parts' 3D
models, about 460 MB in the store), each also as it was at a step or a KRT result. ngspice is there for the `sim_*`
tools and the shell. Each project's server, with all it runs, is held to `memoryMax` (6G: a KiCadRoutingTools step on the
PalmRemote core board peaks at 2.5 GB). When it runs out, the kernel stops a job (they're niced and the first it
picks), the server goes on (`OOMPolicy=continue`) and the job says it ran out of memory.
Jobs last as long as the server: a restart (a deploy) ends them, and they can't be detached from it; each leaves a
record beside its log, so `shell_status` and `route_krt_status` say a job ended with the server. `shell_cancel` and
`route_krt_cancel` stop one cleanly, SIGTERM then SIGKILL after 10 s (`force` at once). After every call that may have changed something the server makes a step: the
open board is saved and the repo's files, as git would commit them, go into a commit on `refs/kicad-mcp/steps`
through an index of its own, so the project's index and branches are untouched and steps are never pushed.
`vcs_list_steps`, `vcs_diff_steps` and `vcs_restore_step` (itself a step) go through them. The shell is a shell on the
VM as that project's user: it reaches what the server does, its repo and the internet, not the deploy key or another
project, and `readonly` mode leaves only the reads.

That API server only exists in KiCad's development branch (what becomes KiCad 11), so every KiCad on the server is
that one (`nix-packages kicad/kicad-master.nix`, pinned, an hour or so to compile, built by that repo's CI and pulled
from the cache), with KiCad MCP Pro patched to open the selected board (`nix-packages kicad/kicad-mcp-pro-headless.patch`)
and kicad-python built from git against it (with `nix-packages kicad/kicad-python-create-items.patch`, its fix for creating items).
**It saves in its own file format (10.99), which KiCad 10 doesn't open**: use a KiCad nightly, or export copies KiCad
10 opens (`kicad-cli pcb downgrade -o board-k10.kicad_pcb board.kicad_pcb`, `kicad-cli sch downgrade`, with KiCad
master). Bump KiCad and kicad-python together, their API definitions have to match.

Each project is a clone of its source, a repo with something committed (GitHub's "Add a README" will do), on
`branch` (main) to start with. After that agents do git themselves, as they would on a PC: `vcs_fetch`,
`vcs_branch` (list, switch, create), `vcs_commit_checkpoint`, `vcs_pull` (merges a branch in, also mid-edit unless
it touches files with uncommitted edits; a conflict is undone and named) and `vcs_push` (never forced). Nothing
moves on its own: work reaches GitHub when an agent pushes, your footprints and documents come in when it pulls, so
tell agents to push when they're done. Files not in git are never touched. The server's git has no key: the
source's url goes through two sockets (`kicad-git-<project>-upload-pack`, `-receive-pack`) that only its server
reaches, and behind each, per connection, the project's sync user runs git's own service on that one repo with
the deploy key. Pushes go through a gate first, a bare repo of the sync user's that refuses pushes to the
protected branches (`protect`, main), force pushes and deletions, and pushes the rest on to GitHub within the same
push (GitHub's own branch protection needs a paid plan for private repos). So agents push branches of their own and
you merge them into main on GitHub. See the flow below. Add a project in
`hosts/virtual/mcp/default.nix` with a free port of its own (9200-9299), deploy `mcp` and `ionos-de` (the route) and
run `homelab-router apply`: `nix-config: labs: edge to mcp` lists each project's port.

```mermaid
flowchart LR
  agent["Agent (Claude)"] -->|"https://mcp.peacocks.me/kicad/&lt;project&gt;/mcp<br/>Bearer token"| edge
  subgraph edge["ionos-de (edge)"]
    nginx["nginx<br/>token check, access log"] --> gw["agentgateway<br/>MCP calls audited, 1h timeouts"]
  end
  gw -->|"WireGuard, router: nix-config: labs: edge to mcp<br/>10.100.1.11:92xx"| proxy
  subgraph mcp["mcp VM, one set per project"]
    proxy["mcp-proxy<br/>mcp-kicad-&lt;project&gt;"] --> pro["KiCad MCP Pro<br/>(patched)"]
    pro -->|"IPC socket<br/>open, edit, save the selected board"| api["headless KiCad<br/>kicad-api-&lt;project&gt;"]
    pro -->|"ERC, DRC, exports"| cli["kicad-cli"]
    pro -->|"a copy of the board in, a routed one back"| krt["KiCadRoutingTools<br/>(background job)"]
    pro -->|"schematics, sync, rules<br/>vcs_fetch, vcs_branch, vcs_pull, vcs_push"| repo[("/var/lib/kicad/&lt;project&gt;<br/>git clone")]
    api -->|"saves boards"| repo
    repo -->|"git, no key"| sock["kicad-git-&lt;project&gt; sockets<br/>upload-pack, receive-pack"]
    sock -->|"per connection, as the sync user"| svc["git service, deploy key<br/>that one repo only"]
  end
  svc -->|ssh| gh["GitHub: the project's repo<br/>any branch the agent picks"]
  you["You, agents on your PC<br/>footprints, documents"] -->|push| gh
```

```nix
homelab.mcp.kicad.projects.palmremote = { port = 9200; url = "git@github.com:you/palmremote.git"; };
```

An ssh source needs a deploy key with write access, one per repo (GitHub allows a key on one repo only): add the
public half to the repo (Settings, Deploy keys, Allow write access), the private half to the mcp VM's secrets. Until
it's there the clone retries every minute, and the project's server starts once it's through.

```sh
ssh-keygen -t ed25519 -N '' -C kicad-palmremote -f kicad-deploy-key-palmremote
sops hosts/virtual/mcp/secrets.yaml   # kicad-deploy-key-palmremote: | <the private key, indented>
```

The clone is made once. To point a project at another source, change its url and move its repo aside (it clones
again on the next start).

A project with no `url` has a source of its own on the VM, `/var/lib/kicad-sync-<project>/source.git`, started with
one empty commit and pushed nowhere. `scratch` (9203) is one, any agent's for trying things without a repo of their
own (`protect = [ ]`, so main takes pushes too). Everything in it is shared with every agent, and only on the VM:
move what's worth keeping into a project of its own.

```nix
homelab.mcp.kicad.projects.scratch = { port = 9203; protect = [ ]; };
```

## router (8118)

The router's config, read-only (`servers/router.nix`, `nix-packages mcp/routeros-export-mcp.py`): the menus of its
export, one menu's commands in the router's order, a search by regular expression, the whole text. The server reads one
file on the VM, a copy of the router's `/export hide-sensitive`. It has no credential of the router and never connects
to it: the router still drops everything the agents zone sends it (`labs: no router access`). `export_info` says how old
the copy is. `homelab-router apply` and `homelab-router snapshot` write the copy
([modules/networking/router/README.md](../../networking/router/README.md#the-export-for-agents)); until the first one the
server answers that there is no export. The copy has no secrets: `homelab-router` removes what `hide-sensitive` leaves
in. `homelab.mcp.router.hide` leaves menus out of the answers, no host uses it now.

## fdfdb (8110)

NAND flash by part number or by the ID its READ ID returns, with the controllers that support it, from
[iTXTech/fdfdb](https://github.com/iTXTech/fdfdb) (CC BY-NC-SA 4.0): the flash tables of Silicon Motion, Phison,
Maxio, JMicron, Innostor, YEESTOR, ChipsBank, Alcor, FirstChip and SandForce tools. `nix-packages mcp/fdfdb-mcp.py`
reads them into one index at build time, so a table whose format changed fails the build. Part numbers keep each
table's spelling (package and mode suffixes), so searches match on substrings and IDs on shared prefixes. Bump
`rev` and `hash` in `nix-packages mcp/fdfdb.nix` for new tables.

## memory (8107)

A knowledge graph for agents, in `/var/lib/mcp-memory`. The server rewrites the whole file on each change, with no
lock. Two agents that write at the same time can lose a change. A crash during a write can break the file.

To keep lines of work apart, give each its own namespace: its own server, port and file.

| Graph | Server | File | Path at the edge |
|---|---|---|---|
| Default | `memory` | `memory.jsonl` | `/memory/mcp` |
| Namespace `<ns>` | `memory-<ns>` | `<ns>.jsonl` | `/memory/<ns>/mcp` |

```nix
homelab.mcp.memory.namespaces.boards = { port = 8120; public = true; };
```

All of them run as `mcp-memory`. The backup takes the whole folder. A new namespace needs its port in the router's
`labs: edge to mcp` rule, and `nix build .#mcp-json && install -m 644 result .mcp.json` when it is public. The edge's
`docs` profile has `/memory/*`, so it covers new namespaces.

## context7 (8104)

Serves its own `/mcp` (no `/sse`). An API key is optional, per client: `--header "Context7-API-Key: <key>"`. From 4.x
the server refuses clients without a key by default. The preset sets `MCP_AUTH_ENFORCEMENT=observe`, so a key stays
optional.
