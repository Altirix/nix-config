# switchboard

[Switchboard](https://github.com/Altirix/switchboard) gives one MCP address per project to many agents. Each
session gets its own server process, its own workspace and its own git branch.

| Item | Value |
|---|---|
| Lab settings | `homelab.switchboard` (this directory) |
| Package and module | `services.switchboard` from [Altirix/nix-packages](https://github.com/Altirix/nix-packages). Upstream `docs/` has all settings. |
| Users | REA and KiCad on `rea`, the playwrights on `mcp-web` ([mcp/README.md](../mcp/README.md)) |

## Parts

| Part | Where | What it does |
|---|---|---|
| Gateway | The VM that runs the servers (`homelab.switchboard.gateway`, set by the kinds' modules) | MCP on 8400, the relay API on 8401, the portal on 8402 |
| Runner | The same VM | Starts each session in a transient unit, with its sidecars in units beside it. As `switchboard-server`, or the kind's user (`runnerKinds.<kind>.user`) |
| Relay | Another VM that reaches GitHub (`homelab.switchboard.relay`), never the gateway's | Pulls each saved branch from the gateway, checks it and pushes it with a deploy key per project |

The gateway's VM reaches nothing. The relay's VM opens the connection to the gateway, so the gateway needs no
egress and holds no GitHub key.

| Host | Kinds | Relay |
|---|---|---|
| `rea` | `rea`, `rea-scratch`, `kicad` (projects in the portal) | On `mcp` |
| `mcp-web` | `playwright-chromium`, `playwright-firefox` (no projects) | None: nothing to push |

A module that adds kinds sets these:

| Option | What |
|---|---|
| `gateway.prefixes` | Paths the edge sends to the gateway whole, for kinds with projects: `/rea`, `/kicad` |
| `gateway.endpoints.<kind>` | A kind with no projects, at `/<kind>/mcp` through agentgateway: `deny`, `timeout` |
| `gateway.kinds.<kind>` | The kind's settings, as in upstream `docs/gateway.md` |
| `gateway.runnerKinds.<kind>` | The runner's caps: `memoryMax`, `user`. The portal can only set lower values. |
| `gateway.relaySecretsFile` | The sops file with the relay's secret. null: no relay. A kind with the `relay` capability needs it. |

## Access

| Address | Sign-in | Who |
|---|---|---|
| `https://mcp.peacocks.me/<prefix>/<project>/mcp` | A bearer token per client (edge site `mcp`) | Agents |
| `https://switchboard.peacocks.me/rea/` | Kanidm (edge site `switchboard`, group `switchboard_admins`) | The owner |
| `https://browser.peacocks.me/mcp-web/` | Kanidm (edge site `browser`, group `switchboard_admins`) | The owner, for the browsers' views |

The edge sets `X-MCP-Client` (the token's client) and `X-Forwarded-User` (the Kanidm user). The gateway and the
portal only trust them from `homelab.publish.proxies`. The portal also trusts `127.0.0.1`, for root's scripts on
the VM. An nftables table stops the sessions' users from reaching the three ports over loopback.

## Projects

Projects are data in the portal, not nix. Add, change and remove them there. No deploy is needed.

1. Open `https://switchboard.peacocks.me/<host>/projects/new`. Give the name, the kind and the repo
   (`git@github.com:<owner>/<repo>.git`).
2. Open the project's page. Copy the deploy key that the relay made.
3. In GitHub, add it to the repo's deploy keys, with write access.

## Secrets

The gateway and the relay share one secret per gateway, in `secrets/switchboard-<host>.yaml` (recipients in
`.sops.yaml`: admin, the gateway's host, the relay's host). The key is `switchboard-relay-<host>`, 16 characters
or more:

```sh
openssl rand -hex 32
sops secrets/switchboard-rea.yaml
```

The deploy keys are only in `/var/lib/switchboard-relay/keys` on the relay's VM (backed up).

## Router

`homelab-router apply` makes the edge's rules (8400, 8402 on each gateway) from the sites. The relay's rule is by hand, in
Altirix/Mikrotik, for each gateway:

```routeros
/ip firewall filter
add chain=forward action=accept connection-state=new src-address=10.100.1.11 dst-address=10.100.1.12 protocol=tcp dst-port=8401 comment="labs: mcp to rea relay" place-before=[find comment="labs: only home and tunnel in"]
```

## Data

The gateway's `stateDir` holds the projects, the samples and the sessions' unpushed work. It is in
`homelab.backup.paths`. Before a reset, drain the host in the portal (`/<host>/drain`), so each session saves its
work first.
