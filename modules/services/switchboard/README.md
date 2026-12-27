# switchboard

[Switchboard](https://github.com/Altirix/switchboard) gives one MCP address per project to many agents. Each
session gets its own server process, its own workspace and its own git branch.

| Item | Value |
|---|---|
| Lab settings | `homelab.switchboard` (this directory) |
| Package and module | `services.switchboard` from [Altirix/nix-packages](https://github.com/Altirix/nix-packages). Upstream `docs/` has all settings. |
| Users | REA and KiCad on `mcp-sandbox`, the playwrights on `mcp-web` as a remote runner of `mcp-sandbox` ([mcp/README.md](../mcp/README.md)). Coding agents on `agent-1` ([agent-pool/README.md](../agent-pool/README.md)) |

## Parts

| Part | Where | What it does |
|---|---|---|
| Gateway | The VM that runs the servers (`homelab.switchboard.gateway`, set by the kinds' modules) | MCP on 8400, the relay API on 8401, the portal on 8402 |
| Runner | The same VM | Starts each session in a transient unit, with its sidecars in units beside it. As `switchboard-server`, or the kind's user (`runnerKinds.<kind>.user`) |
| Relay | Another VM that reaches GitHub (`homelab.switchboard.relay`), never the gateway's | Pulls each saved branch from the gateway, checks it and pushes it with a deploy key per project. One for each gateway: further ones in `relay.others`, each with its own user, secret and keys |
| Remote runner | Another VM (`homelab.switchboard.remoteRunner`, set by the kinds' modules) | Dials the gateway on 8403 over TLS and runs some of its kinds there, with their sidecars |

Each gateway has its own portal, sign-in client and relay. `mcp-sandbox` has no egress and runs unknown samples, `agent-1` reaches package registries and runs
repos' code, so neither can stand in for the other. `mcp-sandbox` reaches only Kanidm, about sign-in tokens. The relay's VM and each remote
runner open the connection to the gateway, so the gateway needs no egress and holds no GitHub key.

| Host | Role | Kinds | Relay |
|---|---|---|---|
| `mcp-sandbox` | Gateway, portal, runner | `rea`, `rea-scratch`, `kicad` (projects in the portal) | On `mcp-data` |
| `agent-1` | Gateway, portal, runner | `code` (projects in the portal) | On `mcp-data`, `switchboard-relay-agent-1` |
| `mcp-web` | Remote runner `mcp-web` | `playwright` (projects in the portal, from the browser preset) | None: nothing to push |

The portal answers only to its own names, and with 421 to any other. They are the domains of the edge's site in front of
it (`gateway.publicNames`).

A remote runner's host sets its kinds in `remoteRunner.kinds.<kind>`: `gateway` (what a session is: capabilities,
view, times, tool lists) and `runner` (what runs: user, caps, server, sidecars). Switchboard's presets give both
halves (`services.switchboard.presets.browser`). The gateway takes them from that host's config, so a new runner needs only its own host's change
and a deploy of both. A remote kind can't have a git workspace, a relay or samples (upstream `docs/gateway.md`,
section 16.3). Its sessions wait 2 minutes for a dropped connection, then the gateway parks them as `runner lost`.

A module that adds kinds sets these:

| Option | What |
|---|---|
| `gateway.prefix` | The path the edge sends to the gateway whole, for every project of every kind: `/sb` |
| `gateway.kinds.<kind>` | The kind's settings, as in upstream `docs/gateway.md` |
| `gateway.runnerKinds.<kind>` | The runner's caps: `memoryMax`, `user`. The portal can only set lower values. |
| `relay.others.<gateway>.secretsFile` | On the relay's VM: a further gateway to serve, with the unit `switchboard-relay-<gateway>` |
| `gateway.secretsFile` | The sops file with the gateway's secrets (below). Needed with a relay or a remote runner. |

## Access

| Address | Sign-in | Who |
|---|---|---|
| `https://mcp.peacocks.me/sb/<project>/mcp` | A scope key, or Kanidm (group `mcp_users`) (edge site `mcp`), as the hub's scopes say | Agents |
| `https://agents.peacocks.me/sb/<project>/mcp` | The same, with the Kanidm client `mcp-agents` and the group `agent_users` (edge site `agents`) | Coding agents |
| `https://switchboard-agents.peacocks.me/agent-1/` | Kanidm (edge site `switchboard-agents`, group `switchboard_admins`) | The owner |
| `https://switchboard.peacocks.me/mcp-sandbox/` | Kanidm (edge site `switchboard`, group `switchboard_admins`) | The owner |

The edge sets `X-MCP-Client` (the Kanidm user's name, else their UUID, or `scope:<name>`), `X-Switchboard-Scope` (the scope that the
hub's check named), `X-Switchboard-User` (a signed-in user's UUID) and `X-Forwarded-User` (the Kanidm user on the
portal). The gateway requires a scope on every MCP request (`scopes = "required"`): without one it answers 403. The gateway and the
portal only trust them from `homelab.publish.proxies`. The portal also trusts `127.0.0.1`, for root's scripts on
the VM. Switchboard's own nftables rule (`runner.firewall`) stops the units' users from reaching the gateway's ports over loopback. On a remote runner,
upstream's table stops the kinds' users from reaching the gateway's 8403.

## Scopes

A scope is a set of projects and profiles, with one key (`sbk_...`) and a list of users (Kanidm ids). The portal
makes them at `https://switchboard.peacocks.me/mcp-sandbox/scopes`, and a new project gets one of its own. The hub
keeps only each key's hash. The edge's agentgateway asks the hub's portal (`/_scope/check`) about each request, with the
key or the token of the client ([web/README.md](../web/README.md), MCP auth).
Set a scope's users (Kanidm ids) and "Sign-in only" on its page, or with `PATCH /api/v1/scopes/<name>` (`users`,
`oauthOnly`).

The hub asks Kanidm about each OAuth token (`portal.identity`, token introspection), at the `auth` VM itself,
`10.100.0.10:8443`, and trusts only that VM's certificate. It needs no secret for it. When Kanidm does not answer, tokens get 503 and
keys still work. A firewall rule on `mcp-sandbox` lets only the gateway's user reach Kanidm, not the sessions.

The profiles are the edge's (`mcpAuth.profiles`, in
`hosts/edge/ionos-de/services.nix`). The edge's site names this hub (`mcpAuth.hub.host`), and the gateway takes its
profiles, `mcpBase` and issuer from that site, so a change there needs a deploy of `ionos-de` and `mcp-sandbox`. Switchboard
refuses a scope that reads the web (a `web` profile, the `playwright` kind) with a `data` profile, a `data` kind or a
project that pushes.

## Projects

Projects are data in the portal, not nix. Add, change and remove them there. No deploy is needed.

1. Open `https://switchboard.peacocks.me/<host>/projects/new`. Give the name, the kind and the repo
   (`git@github.com:<owner>/<repo>.git`).
2. Open the project's page. Copy the deploy key that the relay made.
3. In GitHub, add it to the repo's deploy keys, with write access.

## Secrets

The gateway and the relay share one secret per gateway, in `secrets/switchboard-<host>.yaml` (recipients in
`.sops.yaml`: admin, the gateway's host, the relay's host). The same file holds the key of the runners' listener.

| Key | Format | Who uses it |
|---|---|---|
| `switchboard-relay-<host>` | `openssl rand -hex 32` | The gateway and the relay |
| `switchboard-runners-key` | PEM, the listener's private key | The gateway |
| `switchboard-runners-cert` | PEM, self-signed for `<host>.labs.internal` | The gateway |

Each remote runner has its own file, `secrets/switchboard-runner-<runner>.yaml` (admin, the gateway's host, the
runner's host):

| Key | Format | Who uses it |
|---|---|---|
| `switchboard-runner-<runner>` | `openssl rand -hex 32`, one for each runner | The gateway and the runner |
| `switchboard-runners-cert` | The same certificate as the gateway's | The runner, as its only CA |

Make them, for the gateway `mcp-sandbox` and the runner `mcp-web`. The certificate and key:

```sh
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 -subj /CN=mcp-sandbox.labs.internal -addext subjectAltName=DNS:mcp-sandbox.labs.internal -keyout runners.key -out runners.crt
```

```sh
sops secrets/switchboard-mcp-sandbox.yaml
```

```sh
sops secrets/switchboard-runner-mcp-web.yaml
```

Paste the PEM files as YAML block strings (`switchboard-runners-key: |`; the lint checks the key's length), then
delete `runners.key` and `runners.crt`. The deploy keys are only in `/var/lib/switchboard-relay/keys` on the relay's
VM (backed up).

## Router

`homelab-router apply` makes every rule ([modules/networking/router/README.md](../../networking/router/README.md)):

| Rule | Port | From |
|---|---|---|
| `nix-config: labs: edge to <gateway>` | 8400, 8402 | the edge's sites |
| `nix-config: labs: <relay's host> to <gateway>` | 8401 | `relay.gateway` |
| `nix-config: labs: <runner's host> to <gateway>` | 8403 | `remoteRunner.gateway` |
| `nix-config: labs: <gateway> to <Kanidm's host>` | 8443 | the edge's sign-in server, which the hub asks about OAuth tokens |

## Data

The gateway's `stateDir` holds the projects, the samples and the sessions' unpushed work. It is in
`homelab.backup.paths`. Before a reset, drain the host in the portal (`/<host>/drain`), so each session saves its
work first.
