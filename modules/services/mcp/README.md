# MCP

`homelab.mcp.servers` runs MCP servers for agents, each as its own `mcp-<name>` unit and port. stdio servers
sit behind mcp-proxy: streamable HTTP on `http://<host>:<port>/mcp`, SSE on `/sse`. Nothing authenticates, so
the router decides who reaches which port (Altirix/Mikrotik), and only the edge (with sign-in) puts the low-risk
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
| `hosts/virtual/mcp-data` | `10.100.1.11` | nixos, time, memory, fdfdb, paperless, jlcpcb, digikey, router, Switchboard's relay | hold tokens or data (paperless' and DigiKey's keys, memory's graph, the deploy keys, the router's export), only talk to known APIs |
| `hosts/virtual/mcp-web` | `10.100.1.13` | context7, fetch, searxng; the browsers, Switchboard's `playwright` kind (a remote runner of mcp-sandbox) | read any page an agent names, or docs that anyone can publish (context7), the playwrights run its code: nothing there to steal |
| `hosts/virtual/mcp-sandbox` | `10.100.1.12` | rea, KiCad; the Switchboard gateway and portal of all three (8400) | runs the binaries it analyses and the agents' shells, no egress, reset from a snapshot (rea) |
| `hosts/virtual/monitoring` | `10.100.0.11` | victorialogs | next to the logs it reads: from another VM it would need a rule that opens every log to all of that VM |

A new server goes on `mcp-web` if it reads arbitrary URLs or runs untrusted content, on `mcp-data` otherwise, on a VM of
its own if it runs what it's given. Both pass through the router's `labs: nothing private`. On its own VM a server
reaches nothing either (`config/egress.nft`): not another server, Switchboard's gateway or portal (an nftables table of
its own), or anything else listening there, bar a backend of its own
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

`nix build .#checks.x86_64-linux.mcp` boots the servers `hosts/virtual/mcp-data` and `mcp-web` enable in a VM and calls each from
a client over the network, see `tests/mcp.nix`.

## Router (MikroTik)

Everything that keeps the MCP VMs apart is on the router, so it holds with root lost on either VM. The
hypervisors pin each VM to its address (`security.ipv4_filtering`, networking/README.md), so the router's
`src-address` matches can't be spoofed from labs. Never give `mcp-data`, `mcp-web` or `mcp-sandbox` the `labs-mesh` profile:
VXLAN goes VM to VM past the router.

Who gets in, and what they open, is on the router. `homelab-router apply` makes the three edge rules from what
each VM publishes ([modules/networking/router/README.md](../../networking/router/README.md)): `nix-config: labs: edge to mcp-data` (the public
servers' ports, `public = true`, From outside), `nix-config: labs: edge to mcp-web`, `nix-config: labs: edge to mcp-sandbox` (victorialogs' port goes into
`nix-config: labs: edge to monitoring`). It also makes the rules between the VMs, for
Switchboard: `nix-config: labs: mcp-data to mcp-sandbox` (the relay) and `nix-config: labs: mcp-web to mcp-sandbox` (the
remote runner), and `nix-config: labs: mcp-sandbox to auth` for the hub's questions to Kanidm. The rest is in Altirix/Mikrotik: `labs: tunnel to agents, nothing else`
(no other tunnel peer reaches either VM), `labs: mcp-sandbox opens nothing` (not the router, labs, home or out the
tunnel) and `labs: nothing private` (mcp-data and mcp-web reach the internet, for context7, nixos, searxng and the playwrights,
but never home, mgmt, labs or the edge's tunnel address). ssh from home still reaches them for deploys (`labs: home ssh, rdp`).

Agents reach the servers only through the edge (From outside), on the LAN too. A direct rule would skip the sign-in,
the audit and the denied tools.

The `mcp-data` VM uses `1.1.1.1` for DNS, so it needs nothing from the router itself but time. Every labs NIC drops
IPv6 today (`ipv6_filtering`, no pinned v6 address); if labs ever carries IPv6, the same holds for v6 or a VM with
root egresses over it:

```routeros
/ipv6 firewall filter
add chain=forward action=drop connection-state=new src-address=<mcp-sandbox v6> comment="labs: mcp-sandbox opens nothing (v6)" place-before=0
add chain=input action=drop connection-state=new src-address=<mcp-sandbox v6> comment="labs: mcp-sandbox opens nothing (v6)" place-before=0
```

Check with `/ip firewall filter print stats where comment~"mcp"`: the edge's 502s with
`labs: edge only to its sites` counting mean a port missing from `nix-config: labs: edge to mcp-data`. If the router
ever masquerades into labs, the edge arrives as `10.100.0.1` instead of `10.0.0.1` and every edge rule misses.

## From outside

The servers marked `public` (nixos, time, memory, fdfdb, paperless, jlcpcb, digikey, router; context7, fetch and searxng on
`mcp-web`; Switchboard's projects on `mcp-sandbox`) are published (`homelab.publish`), and the edge's `mcp` site
(`hosts/edge/ionos-de/services.nix`, `from = [ "mcp-data" "mcp-web" "mcp-sandbox" ]`)
serves them, and victorialogs on the monitoring VM, which the site names itself, at `https://mcp.peacocks.me/<server>/mcp`, proxied over the tunnel (streamable
HTTP only, SSE is deprecated). A server's `edgeDeny` tools are refused there and left out of its tool list
(agentgateway): searxng's `web_url_read`, so fetch is the one page reader. The browsers' tools that reach past the
browser are refused by Switchboard (`tools.deny`, servers/playwright.nix). Their views are in the Switchboard portal
behind Kanidm (Solving a challenge). The router only lets the edge's tunnel address `10.0.0.1` in on the exposed
servers' ports (`nix-config: labs: edge to mcp-data`), so a compromised edge still doesn't reach the others. Never add
a wireguard forward to `10.100.1.11`, `.12` or `.13`: forwards arrive from `10.0.0.1` too and would skip the sign-in.
Exposing another server takes both: `public = true` on it, and `homelab-router apply`, which adds its port to its
VM's `nix-config: labs: edge to` rule.

Switchboard's projects (REA, KiCad, the browsers) are also routed, `https://mcp.peacocks.me/sb/<project>/mcp` →
mcp-sandbox's Switchboard `10.100.1.12:8400`. It runs code a caller hands it but reaches nothing (the router drops what
it opens, but its logs and the hub's questions to Kanidm; snapshot reset), so a leaked key lands in a dead-end sandbox. That rests on `labs: mcp-sandbox opens nothing`
being live, and covering IPv6 too if labs carries it.

### Who gets in

The site has `mcpAuth` ([web/README.md](../web/README.md), MCP auth). Switchboard's hub on mcp-sandbox decides every
request, for both kinds of client:

| Client | Credential | Opens |
|---|---|---|
| claude.ai, the Claude apps, Claude Code on a laptop | Sign-in with Kanidm (OAuth, client `mcp`, scope `sb`, group `mcp_users`). The client does it by itself on the first 401. | The scopes that list the person's id |
| An agent on one project, a cloud session | A Switchboard scope key, `Authorization: Bearer sbk_...` | The scope's projects, and the profiles ticked on it |

A scope holds projects (REA, KiCad, the browsers) and profiles (the servers outside Switchboard):

| Profile | Servers | Endpoint of all of them | Kind |
|---|---|---|---|
| `web` | context7, fetch, searxng, nixos (it reads the public wiki) | `/web/mcp` | reads the web |
| `hw` | jlcpcb, fdfdb, digikey | `/hw/mcp` | private data (keys) |
| `docs` | time, paperless, memory | `/docs/mcp` | private data |
| `lab` | router (its export, read-only, no secrets) | `/lab/mcp` | private data |
| `logs` | victorialogs (every log, read-only) | `/logs/mcp` | private data |

Reading the web never goes in one scope with private data or a project that pushes: Switchboard refuses it. The
browsers' kind (`playwright`) counts as web, as the `web` profile does. So a design (its REA and KiCad projects, with
`hw` if needed) is one scope, and research (`web`, and a project of the `playwright` kind) another. Each server also
has its own endpoint, `/<server>/mcp`, in the same profile. A server names its profile on its host
(`homelab.mcp.servers.<name>.profile`); the edge defines the profiles. The router server is alone in `lab` and
victorialogs in `logs`, so a scope opens the lab's config or its logs only when it asks for them.

In the portal, `https://switchboard.peacocks.me/mcp-sandbox/scopes`:

- A new project gets a scope and a key of its own. The key shows once. Revoke or rotate it there. An old key stops at
  once.
- Add a person to a scope by their Kanidm id (`kanidm person get <name>` shows it). A token can ask for one scope
  with `sb:<name>`. Without it, the hub takes the person's scope that opens the path, but refuses a person whose scopes
  together mix the web with private data or git.
- Name the scope of a profile as the profile: `web`, `hw`, `docs`, `lab`, `logs`. A client that signs in for `/docs/mcp` asks for
  `sb:docs`, so its token opens the scope `docs` only ([web/README.md](../web/README.md), One scope for each token).
- `oauthOnly` on a scope refuses its key: only its people open it.

No deploy for any of it.

Set it up: point an A record for `mcp.peacocks.me` at the VPS (ACME needs it before the first deploy), add the router
rules (Altirix/Mikrotik), deploy `auth` (the `mcp` client and the `mcp_users` group), `mcp-data`, `mcp-web`, `mcp-sandbox`, then `ionos-de`.

Check from anywhere, without a credential (401 and the metadata URL), then with a scope key:

```sh
curl -i https://mcp.peacocks.me/docs/mcp -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"0"}}}'
```

```sh
curl -i https://mcp.peacocks.me/docs/mcp -H "Authorization: Bearer $SWITCHBOARD_KEY" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"0"}}}'
```

claude.ai: Settings, Connectors, Add custom connector, URL `https://mcp.peacocks.me/docs/mcp`, OAuth client ID `mcp`, no
secret. It signs in with Kanidm. `/web/mcp` and `/hw/mcp` are connectors of their own. Turn on either the web one or
the private ones in a chat, never both (Two configs).

Claude Code on a laptop, then `/mcp` to sign in:

```sh
claude mcp add --transport http docs https://mcp.peacocks.me/docs/mcp --client-id mcp
```

### Two configs

A scope never mixes the web with private data, but a client can hold several scopes at once. Then a page it reads could
steer its private tools. So this repo has the combined endpoints in two files, and a session loads one:

| File | Profiles | Loaded |
|---|---|---|
| `.mcp.json` | `docs`, `hw`, `lab`, `logs` | by Claude Code in this repo |
| `.mcp.web.json` | `web` | only when asked for, in place of the other |

```sh
claude --strict-mcp-config --mcp-config .mcp.web.json
```

This covers the lab's servers only. Claude Code's own WebFetch and WebSearch read the web in any session: refuse them
in a session that must not.

Both files are generated (`mcp-json.nix`). After adding or removing a profile, run this. The lint check fails until you
do.

```sh
nix build .#mcp-json && install -m 644 result/.mcp*.json .
```

Claude Code cloud sessions read `.mcp.json` too, but not the threads of a Claude project (next section). They can't sign in, so they use a scope key: in the cloud
environment's settings, allow `mcp.peacocks.me` under Network access, and add the key as a network secret for
`mcp.peacocks.me`. The agent proxy adds `Authorization: Bearer sbk_...` outside the VM, and the key never reaches
the session. Check that its calls show up as `mcp.client` `scope:<name>` in ionos-de's agentgateway log
(`journalctl -u agentgateway`).

### One Claude project, one Switchboard project

A claude.ai connector belongs to the account, so every Claude project gets it. To open a Switchboard project to one Claude
project only, give that one a cloud environment of its own with the scope's key. Its threads load no MCP server from a
repo, so they call the tools from the shell, with `scripts/mcp-client.py` (Python, no packages).

1. In the environment: the scope key as a network secret (Bearer) for `mcp.peacocks.me`, and this setup script:

   ```sh
   curl -fsSL https://raw.githubusercontent.com/Altirix/nix-config/main/modules/services/mcp/scripts/mcp-client.py -o /usr/local/bin/mcp-client
   chmod 755 /usr/local/bin/mcp-client
   echo https://mcp.peacocks.me/sb/<project>/mcp > /etc/mcp-client.url
   ```

2. In the Claude project: select that environment, and add to its instructions:

   ```text
   This project's MCP tools are on a remote server. Reach them with the shell command mcp-client:
   mcp-client tools, mcp-client tools <tool> for its arguments, mcp-client call <tool> '<json>'.
   The server has its own working copy of the repo, not this clone. Save work there with workspace_save.
   All calls share one session. When the work is done, run mcp-client end: a project has only 3 sessions.
   ```

3. In the portal, on the scope's page: "Sign-in only" off and no sign-in users. Then remove the connector, if there is one.

Changes reach new threads only. One environment holds one key: two secrets for the same host don't both get sent.

## Usage

Four views, all in VictoriaLogs (`modules/services/monitoring`), in Grafana's Explore or the Logs dashboard:

- **Every client, per request**: the edge's access log (`SYSLOG_IDENTIFIER:nginx_access`) has the client's address, path,
  status and duration of each request through `mcp.peacocks.me`.
- **Every client, per tool call**: `mcp.peacocks.me` is audited (`audit = true` in
  `hosts/edge/ionos-de/services.nix`): its MCP endpoints go through agentgateway on the edge, which understands
  MCP. Each call goes to the monitoring VM over OTLP with the tool (`mcp.tool.name`, `mcp.tool.target` the server), its
  arguments and result (`mcp.arguments`, `mcp.result`, `mcp.error`) and the client (`mcp.client`: the Kanidm
  user's name, or their UUID until `homelab.sso.server.people.<name>.uuid` is set, or `scope:<name>`);
  a shorter line without arguments and results goes to the edge's journal (`_SYSTEMD_UNIT:agentgateway.service`).
  Arguments and results can hold whatever the tools were given or fetched, the monitoring VM keeps them for its
  retention. REA's uploads and shared files aren't MCP and pass straight through.

  ```
  mcp.tool.name:* | fields _time, mcp.client, mcp.tool.target, mcp.tool.name, mcp.arguments, mcp.result
  mcp.tool.name:* | stats by (mcp.client, mcp.tool.target, mcp.tool.name) count()
  mcp.error:* | fields _time, mcp.tool.target, mcp.tool.name, mcp.error
  ```

- **Where servers reach out to**: the `mcp-data` and `mcp-web` VMs log each server's first TCP or UDP connection to
  every address and port, then none to that one for an hour (each runs as its own `mcp-<name>` user), kernel lines
  like `mcp-egress searxng: ... DST=1.2.3.4 ... DPT=443`. Addresses only, the name it looked up isn't there.

  ```
  _HOSTNAME:in("mcp-data", "mcp-web") "mcp-egress" | extract "mcp-egress <server>: " | extract "DST=<dst> " | extract "DPT=<port> " | stats by (server, dst, port) count()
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
APIs, never pages. Both are on `mcp-data` and public, cloud sessions included.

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
Secret in the host's secrets, then turn it on in `hosts/virtual/mcp-data/default.nix` (`digikey.enable = true`). The host
doesn't build with it on and them missing.

```sh
sops hosts/virtual/mcp-data/secrets.yaml   # digikey-client-id: <id>, digikey-client-secret: <secret>
```

## Web: searxng (8113) and the browsers (Switchboard's `playwright` kind, 8400)

On `mcp-web`, an agent goes from cheapest to heaviest:

1. **searxng** searches. Its own SearXNG on loopback (`homelab.mcp.searxng.port`, 8888) asks Google, Bing, Brave, Qwant, Mojeek
   and the rest from this VM and merges them, so an engine that rate-limits doesn't fail the search. Pick engines
   with `engines` or a bang in the query (`!go`, `!bi`, `!br`, `!qw`): Bing, Mojeek, Qwant, Google and Brave are on,
   DuckDuckGo and Startpage off, they answer it with CAPTCHAs (`servers/searxng.nix`). Its `web_url_read` is refused at
   the edge, fetch reads the pages. Public, so cloud sessions search through it too.
2. **fetch** reads a plain page as markdown (`/fetch/mcp`), robots.txt honoured, private addresses refused.
3. **Chromium** (`/sb/<project>/mcp`), then **Firefox** (`/sb/<project>/firefox/mcp`), to open a page. A site that
   challenges one browser often lets the other through.
4. A challenge neither passes (a captcha, Turnstile) is for a person, below.

Datasheets: Chromium shows a PDF in its viewer, text and drawings alike, and gets past sites that refuse plain fetches
(LCSC answers them 403). `browser_take_screenshot` returns the screen to the agent as an image, so pinouts, package
dimensions and land patterns are read off a screenshot. The viewer takes `#page=N&zoom=200` on the URL, page N at
200%, rather than scrolling to it. Firefox downloads a PDF instead of showing it.

Both are one Switchboard kind, `playwright`, made with Switchboard's browser preset (`servers/playwright.nix`). It
runs on `mcp-web`, as a remote runner of mcp-sandbox's Switchboard ([switchboard/README.md](../switchboard/README.md)).
Its projects are data in the portal, like REA's: make one for research (for example `research`), and put it in a
scope with the `web` profile. Each MCP session gets its own Playwright and browser in a systemd unit of their own, so
agents never see each other's tabs, cookies or downloads. What a browser downloads or saves goes to the session's
`output/`, gone when the session ends (DELETE or 30 idle minutes). `homelab.mcp.playwright.maxSessions` (3) caps the
live sessions per project, `memoryMax` (1500M) each one.

| Browser | MCP |
|---------|-----|
| Chromium | `https://mcp.peacocks.me/sb/<project>/mcp` |
| Firefox | `https://mcp.peacocks.me/sb/<project>/firefox/mcp` |

Each browser is headed, on a display of its session's own (the preset's `display` sidecar: Xvnc with an X cookie,
and websockify), with real fonts and `config/playwright-<browser>.json` taking off what marks a driven browser
(Chromium's automation switches), and `config/playwright-firefox-init.js` Firefox's `navigator.webdriver`, which no
pref turns off under Playwright. That makes them harder to tell from a person, not impossible: vendors that look for
the driver's protocol still can.

### Solving a challenge

The agent stops at the challenge and gives the browser and the page's title. Open
`https://switchboard.peacocks.me/mcp-sandbox/views/` (Switchboard's portal, signed in through Kanidm, group
`switchboard_admins`), pick the session and its View: noVNC, connected to that session's display. Solve it there
and tell the agent to carry on, the clearance stays in its context.

The display's X socket is only in the session's private `/tmp` (`sharedTmp`), never an abstract socket or TCP, it
takes only clients with the session's X cookie, and its VNC is only on a unix socket that only the portal reaches. The portal takes the display's WebSocket only from its
own pages (the `Origin`). Code an agent runs in a browser reaches no other session's display, and not the gateway or
the portal (`config/egress.nft` and Switchboard's nftables table).

The browsers run on `mcp-web`, as a remote runner of mcp-sandbox's Switchboard ([switchboard/README.md](../switchboard/README.md),
Remote runners). The sessions, their addresses and their views are mcp-sandbox's. No client gets the tools that reach past
the browser (`browser_run_code`, `browser_file_upload`, `browser_install`): Switchboard leaves them out of the
list and refuses a call (`tools.deny`). Every client gets them through `mcp.peacocks.me`, with a scope that holds
the project.

And the order above for the agent, in `~/.claude/CLAUDE.md`:

```md
## Web access
1. For parts, use jlcpcb (JLC/LCSC) and digikey before any website.
2. Search with searxng; add a bang (!go, !bi, !br, !qw) to target one engine.
3. Open results with fetch. Read a datasheet in the Chromium browser's PDF viewer: go to <pdf url>#page=N&zoom=200 for
   page N at 200%, and take a screenshot to see a pinout, package drawing or land pattern.
4. If the page is empty, needs JavaScript or is blocked, use the Chromium browser.
5. If it's challenged, try the Firefox browser.
6. If both are challenged, stop, tell me which browser and the page's title, and wait. I solve it in its view
   at https://switchboard.peacocks.me/mcp-sandbox/views/.
```

## rea (Switchboard, 8400)

Decompiles with Ghidra, reads APKs with JADX, runs samples and unpacks firmware. It only runs on `hosts/virtual/mcp-sandbox`
(`10.100.1.12`), behind Switchboard ([switchboard/README.md](../switchboard/README.md)). Each MCP session gets its own
REA in a systemd unit of its own, so agents never close or replace each other's target. A session idle for 30
minutes ends, and its REA with it.

| Port | What | Who reaches it (router) |
|---|---|---|
| 8400 | MCP, `https://mcp.peacocks.me/sb/<project>/mcp` | the edge (`nix-config: labs: edge to mcp-sandbox`) |
| 8401 | the relay API | `mcp-data` only (`nix-config: labs: mcp-data to mcp-sandbox`) |
| 8402 | the portal, `https://switchboard.peacocks.me/mcp-sandbox/` behind Kanidm | the edge (`nix-config: labs: edge to mcp-sandbox`) |
| 8403 | the remote runners' TLS listener | `mcp-web` only (`nix-config: labs: mcp-web to mcp-sandbox`) |

A repo's `.mcp.json` points at its project:

```json
{ "mcpServers": { "rea": { "type": "http", "url": "https://mcp.peacocks.me/sb/<project>/mcp" } } }
```

`https://mcp.peacocks.me/sb/rea-scratch/mcp` is for a one-off sample: it has no project, no samples and no repo,
and nothing in it is kept. Add it to a scope in the portal to open it.

### Projects and samples

Projects are data in the portal, not nix: add one at `https://switchboard.peacocks.me/mcp-sandbox/projects/new`, with the
kind `rea` and the repo (`git@github.com:<owner>/<repo>.git`). The relay on `mcp-data` makes a deploy key for the
project. Add it from the project's page to the repo's deploy keys, with write access. No deploy is needed.

Samples are uploaded in the portal (`/rea/samples`), up to 1G. Sessions read them at
`/var/lib/rea/switchboard/projects/<project>/samples/<name>` (also `SWITCHBOARD_SAMPLES` and the `samples_list`
tool), read-only. Agents can't add or delete samples, and the relay refuses a push that holds a sample.

Each session works on a branch of its own, in a git workspace (REA's cwd). Evidence bundles
(`export_evidence_bundle`), names and notes go in the workspace, and the relay pushes the branch to the repo. That
is how sessions share work: another session imports a bundle from the branch. Nothing else in a session survives
it ending (DELETE, 30 idle minutes, a reset), so agents commit after every finding worth keeping.

Bundles carry findings as evidence records, not a Ghidra database: importing one doesn't rename anything in the
importing session's binary, so every session pays Ghidra's analysis (~90 s for a 1 MB firmware) on its first
query. Names and comments go in the repo (address, name, why) and are re-applied with `set_addresses_names` and
`annotate_native_function`.

Each session takes about 1.5 times Ghidra's heap (`homelab.mcp.rea.ghidraHeap`, 1G here) once it has a target open,
and at most `homelab.mcp.rea.memoryMax` (its unit's MemoryMax): past it the kernel ends that session, not the VM.
`homelab.mcp.rea.maxSessions` caps the live sessions of each project.

All sessions run as one user (`switchboard-server`) and only see their own folder and their project's samples. That
keeps samples apart, not agents. A scope key opens only its scope's projects, and Switchboard checks the scope again.
A Kanidm sign-in opens only the projects of the scopes that list the person.

### Moving from the old layout

Before Switchboard, each project was `/var/lib/rea/<project>/` with `samples/`, `shared/` (evidence, Ghidra
output), `scratch/` and `home/`. `rea-migrate` moves them, one time, after the first deploy with Switchboard. On mcp-sandbox,
as root, give each project its repo:

```sh
sudo rea-migrate ig5236=git@github.com:<owner>/<repo>.git sm2262=git@github.com:<owner>/<repo>.git
```

For each old project it makes a `rea` project (with the repo, when given), uploads each sample through the portal
and moves the folder to `/var/lib/rea/legacy/<project>`. A project with a sample it can't upload (a name that starts
with a dot, say) stays where it is: rename the sample and run it again. A project without a repo works, but the
relay can't push it: set the repo in the portal later. Then commit what to keep from `legacy/<project>/shared/`
to the project's repo, and remove `/var/lib/rea/legacy` when done.

### Thumb firmware: Ghidra headless

REA's raw loader and its seeds (`REA_GHIDRA_SEED_FILE`) decode everything as ARM: its own notes list Thumb-only and
Cortex-M as unsupported, so Thumb code (most ARM firmware since Cortex-M and -R) comes out as bad instructions. With
`dynamic`, an agent runs Ghidra itself through `capture_process_scenario`, the mcp-sandbox VM's copy at fixed paths:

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
    "/tmp/ghidra", "isp", "-import", "/var/lib/rea/switchboard/projects/sm2262/samples/isp.bin",
    "-loader", "BinaryLoader", "-loader-baseAddr", "0x0", "-processor", "ARM:LE:32:v7",
    "-scriptPath", "/etc/rea/ghidra-scripts",
    "-preScript", "ReaThumbSeeds.java", "/var/lib/rea/switchboard/projects/sm2262/samples/isp-seeds.txt",
    "-postScript", "ReaExportDecompiled.java", "ghidra/isp.c",
    "-deleteProject"
  ],
  "environment": { "JAVA_HOME": "/etc/rea/jdk" },
  "timeout_ms": 1800000,
  "idle_timeout_ms": 600000
}
```

The C is then `ghidra/isp.c` in the workspace, pushed with the branch. Make the folders first (`mkdir -p /tmp/ghidra ghidra`). `ARM:LE:32:v7` takes both ARM and
Thumb (Cortex-R, A); `ARM:LE:32:Cortex` is Thumb-only (Cortex-M). The run shares the session's memory cap
(`memoryMax`) with REA's own Ghidra, and nothing from it reaches REA's session: it's a separate import.

### Dynamic analysis

`homelab.mcp.rea.dynamic = true` builds REA in full: `capture_process_scenario` runs the command it's given
under a PTY, `capture_browser_scenario` drives Chromium (`executable_path` `/etc/rea/chromium`, Playwright's own
build). Both work under the unit's sandbox as it is, nothing is relaxed. Samples run as the session's user and see what it
sees: the store, world-readable `/etc`, its own folder and its project's samples. Samples aren't executable, copy one
first (`capture_process_scenario` with `install -m755 $SWITCHBOARD_SAMPLES/<name> /tmp/<name>`). rizin (`execute_rizin_command`, ESIL
emulation, debug sessions) and objdump are there; gdb, Frida and adb aren't on PATH, so their tools still fail, and binaries built for other distributions need their own
loader (no nix-ld), Electron apps included. `homelab.mcp.rea.firmware = true` adds binwalk and unblob (26.6, the
release REA takes) so `inspect_firmware_regions` and `extract_firmware` work; they parse untrusted blobs with
their own extractors, which is why they stay on this VM.

The VM serves nothing else (asserted), holds only Switchboard's secrets (the relay's, and the key of the runners' listener) and is contained:

- **Who connects**: the router, `nix-config: labs: edge to mcp-sandbox`,
  `nix-config: labs: mcp-data to mcp-sandbox` for the relay and `nix-config: labs: mcp-web to mcp-sandbox` for the browsers'
  runner. `homelab-router apply` makes them.

- **Egress**: the router's `labs: mcp-sandbox opens nothing` drops every connection the VM opens but its journal's to the
  monitoring VM's insert port (`labs: mcp-sandbox ships logs`) and the hub's questions to Kanidm (`nix-config: labs: mcp-sandbox to auth`), so samples can't phone home or scan labs, and browser scenarios only load `http://127.0.0.1` pages. Nothing on the VM
  enforces it, so root there changes nothing. It has no DNS or NTP either, and deploys push the closure (no
  `--use-substitutes`).

- **Data**: `/var/lib/rea` is the `rea-data` volume, which the instance snapshot doesn't include. Switchboard
  won't start without it. Create it once:

  ```sh
  incus storage volume create ceph rea-data --type=block size=100GiB
  incus config device add mcp-sandbox data disk pool=ceph source=rea-data
  ssh admin@mcp-sandbox.labs.internal lsblk                           # the new, empty disk, e.g. sdb
  ssh admin@mcp-sandbox.labs.internal 'sudo mkfs.ext4 -L rea-data /dev/sdb'
  ```

- **Reset**: snapshot the VM stopped once installed (and again after each deploy), roll its root back when no
  session is running. It restarts every session, the volume (and whatever samples wrote to it) stays:

  ```sh
  incus stop mcp-sandbox && incus snapshot create mcp-sandbox clean --reuse && incus start mcp-sandbox
  incus snapshot restore mcp-sandbox clean
  ```

  It gets no daily snapshot (`homelab.vm.snapshots`): ZFS refuses to go back past a newer one.

## KiCad (Switchboard on mcp-sandbox, 8400)

`homelab.mcp.kicad` (`servers/kicad.nix`) runs KiCad projects behind mcp-sandbox's Switchboard gateway
([switchboard/README.md](../switchboard/README.md)), beside REA. Each MCP session gets its own KiCad MCP Pro server
and its own headless KiCad, in a systemd unit of their own, on a branch of its own. Agents never share a server, a
board or a working tree. They share work through the project's repo: the relay on `mcp-data` pushes each session's branch.

| What | Where |
|---|---|
| MCP | `https://mcp.peacocks.me/sb/<project>/mcp` |
| Projects, sessions, branches | `https://switchboard.peacocks.me/mcp-sandbox/` (Kanidm) |
| Limits | `homelab.mcp.kicad.memoryMax` (6G) per session, with all it runs; `maxSessions` (3) per project |

A repo's `.mcp.json` points at its project:

```json
{ "mcpServers": { "kicad": { "type": "http", "url": "https://mcp.peacocks.me/sb/<project>/mcp" } } }
```

### Projects

Projects are data in the portal, not nix. No deploy is needed to add one.

1. Open `https://switchboard.peacocks.me/mcp-sandbox/projects/new`. Give the name, the kind `kicad` and the repo
   (`git@github.com:<owner>/<repo>.git`, with something committed).
2. On the project's page, copy the deploy key that the relay made.
3. In GitHub, add it to the repo (Settings, Deploy keys, Allow write access).

A project with no repo works too: its work stays on mcp-sandbox, in the gateway's cache, and the relay pushes it nowhere.

Put a `.gitignore` in each repo. The gateway's git does not read the system's ignore file, and a save commits every
change. Copy `config/kicad-gitignore` (KiCad's lock files, view settings, caches and backups, the server's reports).

### Git in a session

The session's working tree has no `.git`: the gateway keeps the git directory apart and runs git itself. Agents use
Switchboard's tools for git, not KiCad MCP Pro's `vcs_*` tools or `git` in `shell_run`:

| Tool | What it does |
|---|---|
| `workspace_checkout` | Before any other tool: work on an `agent/...` branch that exists |
| `workspace_save` | Commit every change and move the branch. The relay pushes it. |
| `workspace_status` | The branch, and the relay's last report on it |

Each session is on a new `agent/<client>-<id>` branch by default. The relay refuses a push to a protected branch.
You merge the agents' branches on GitHub. When a session ends (DELETE, 30 idle minutes, a drain), the gateway saves
what changed as a `WIP` commit and the relay pushes it.

### What the server does

Boards are edited live through KiCad itself, headless: the session's `api` sidecar runs `kicad-cli api-server`,
KiCad's API without a GUI. An agent picks the board with `kicad_set_project` (`pcb_file`), works on it (placing,
routing, zones, `pcb_save`), then selects the next one: the one before is saved and closed. ERC/DRC, BOM and exports
run through `kicad-cli`. The `builder` tool set (`mode = "write"`, the default) edits schematics and boards;
`readonly` keeps agents to inspecting, checking and exporting. Its outputs still need your review before
fabrication.

Routing (`mode = "experimental"` on mcp-sandbox, KiCad MCP Pro keeps it behind that) is KiCadRoutingTools
(`nix-packages kicad/kicad-routing-tools.nix`, built from source, its Rust router too), in place of FreeRouting.
`route_krt_start` saves the open board, copies it with its `.kicad_pro` and `.kicad_dru` into `.kicad-mcp/krt/` and
runs a script there in the background (`autoroute.py` for the whole chain, or one step). `route_krt_status` reports
its steps, then the result; agents check it every 5-10 minutes. `route_krt_apply` makes the routed board the
project's board, which KiCad reloads: live edits made since the copy are lost. `route_krt_docs` has its
documentation and routing skills. Keep the `.kicad_pro` and `.kicad_dru` limits the same: autoroute.py goes by the
`.kicad_dru` where they differ (`nix-packages kicad/kicad-mcp-pro-krt.patch`). `route_differential_pair`,
`route_tune_length` and `tune_diff_pair_length` write their targets into `<project>.kicad_dru`; DRC checks them.

Agents also get the project as on a PC (`nix-packages kicad/kicad-mcp-pro-workspace.patch`): `file_list`,
`file_read`, `file_search`, `file_write` and `file_edit` in the working tree (binary files as base64, up to 8 MB);
`shell_run`, a bash in the working tree with kicad-cli, ngspice, Python with numpy, scipy, shapely and Pillow, and
KiCadRoutingTools in `$KRT` (long commands go on as jobs: `shell_status`, `shell_cancel`); `kicad_ipc`, any request
of KiCad's API as JSON on the open board; and the board as images: `pcb_render_png`, `pcb_render_visual_diff` and
`pcb_render_3d` (with the parts' 3D models, about 460 MB in the store). When a job runs out of memory, the kernel
stops the job, and the job says so. Jobs end with the session.

The API server is only in KiCad's development branch (what becomes KiCad 11), so every KiCad here is that one
(`nix-packages kicad/kicad-master.nix`, pinned, built by that repo's CI and pulled from the cache), with KiCad MCP
Pro patched to open the selected board (`nix-packages kicad/kicad-mcp-pro-headless.patch`) and kicad-python built
from git against it. **It saves in its own file format (10.99), which KiCad 10 does not open**: use a KiCad nightly,
or export copies (`kicad-cli pcb downgrade -o board-k10.kicad_pcb board.kicad_pcb`, `kicad-cli sch downgrade`, with
KiCad master). Bump KiCad and kicad-python together, their API definitions have to match.

```mermaid
flowchart LR
  agent["Agent (Claude)"] -->|"https://mcp.peacocks.me/sb/&lt;project&gt;/mcp<br/>scope key or Kanidm token"| edge
  subgraph edge["ionos-de (edge)"]
    nginx["nginx"] --> gw["agentgateway<br/>token or key: the hub decides<br/>MCP calls audited"]
  end
  gw -->|"router: labs: edge to mcp-sandbox<br/>10.100.1.12:8400"| sb
  subgraph rea["mcp-sandbox VM"]
    sb["Switchboard gateway<br/>a session per agent"] --> unit
    subgraph unit["session unit, as switchboard-server"]
      pro["KiCad MCP Pro"] -->|"IPC socket"| api["headless KiCad<br/>(api sidecar)"]
      pro --> tree[("working tree<br/>agent/... branch")]
      api -->|"saves boards"| tree
    end
    sb -->|"workspace_save"| cache[("cache.git")]
  end
  relay["relay on mcp-data<br/>deploy key per project"] -->|"pulls saved branches<br/>router: labs: mcp-data to mcp-sandbox relay"| cache
  relay -->|ssh| gh["GitHub: the project's repo"]
```

### Moving from mcp

Before Switchboard, each project was a clone in `/var/lib/kicad/<project>` on `mcp-data`, with a deploy key
of its own. Before the deploy that removes them, push what is not yet on GitHub. On mcp-data:

```sh
for d in /var/lib/kicad/*/; do echo "$d"; sudo git -C "$d" status --short; sudo git -C "$d" log --oneline --branches --not --remotes; done
```

Then for each project:

1. Make it in the portal, as above, with the same repo. Add the new deploy key to the repo.
2. In GitHub, remove the old deploy key (`kicad-<project>`).

The `scratch` project had no repo: copy what is worth keeping from `/var/lib/kicad-sync-scratch/source.git` first.
After the deploy, remove the old folders on mcp-data:

```sh
sudo rm -rf /var/lib/kicad /var/lib/kicad-sync-*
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
`labs: edge to mcp-data` rule, and
`nix build .#mcp-json && install -m 644 result/.mcp*.json .` when it is public. A namespace is in the default graph's profile.

## context7 (8104)

Serves its own `/mcp` (no `/sse`). An API key is optional, per client: `--header "Context7-API-Key: <key>"`. From 4.x
the server refuses clients without a key by default. The preset sets `MCP_AUTH_ENFORCEMENT=observe`, so a key stays
optional.
