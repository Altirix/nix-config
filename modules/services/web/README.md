# web

nginx sites on the edge. A site serves files, proxies to an upstream, or serves what lab hosts publish. It can
also get a certificate and check who gets in.

| Item | Value |
|---|---|
| Host | `hosts/edge/ionos-de`. `modules/edge.nix` sets `homelab.web.enable`. |
| Sites | `hosts/edge/ionos-de/services.nix`, plus the site of the SSO gateway ([sso/README.md](../sso/README.md)) |
| `default.nix` | nginx: the sites (`homelab.web`) |
| `options.nix` | The options of `homelab.web` |
| `sites.nix` | The sites with what their `from` hosts publish, and the names the other files share |
| `oauth2-proxy.nix` | Sign-in for `sso` sites |
| `agentgateway.nix` | The audit of MCP tool calls on `audit` sites, and the question to the hub on `mcpAuth` sites |
| `probe.nix` | A timer that checks each audited MCP endpoint and each `mcpAuth` hub (`scripts/mcp-probe.py`) |
| `publish.nix` | What a lab host offers to a site (`homelab.publish`) |
| `limits.nix` | The limits of one location, shared by sites and `homelab.publish` (Limits) |
| `config/` | nginx snippets with `@name@` placeholders |
| Test | `tests/web.nix` |

nix does not manage the files of a `root` site. Copy them in as `admin` (rsync).

## Site options

Each site is `homelab.web.sites.<name>`.

| Option | Default | Meaning |
|---|---|---|
| `root` | `null` | Serve files from this directory. |
| `upstream` | `null` | Proxy `/` to this URL, e.g. `http://10.100.0.20:8080`. |
| `upstreamCertificate` | `null` | The only certificate an https `upstream` may use. `null` does not check it. |
| `from` | `[ ]` | Hosts whose `homelab.publish` this site serves, at their labs address. |
| `locations` | `{ }` | More path prefixes, each to its own upstream: `"/time/mcp" = "http://10.100.1.11:8106/mcp"`. |
| `domains` | `[ ]` | The first is the server name, the rest are aliases. Empty answers any name. |
| `https` | `false` | Get an ACME certificate for `domains`. Plain HTTP redirects to it. |
| `address` | `null` | Only answer on this address. `null` answers on all addresses. |
| `allow` | `null` | Only these client addresses or networks get in, others get a 403. The status page leaves the site out. `null` lets everyone in. |
| `default` | `false` | Answer requests that no other site claims. |
| `maxBodySize` | `null` | nginx `client_max_body_size`, e.g. `"1g"`. |
| `limits` | `{ }` | Limits of single `locations`, and of the whole site as `"/"`, over what the `from` hosts publish (Limits). |
| `sso` | `null` | Kanidm sign-in in front of the site. `true`, or `{ title; groups; }`. `groups` default: `[ "web_users" ]`. |
| `mcpAuth` | `null` | Switchboard's hub decides each request, for an OAuth access token or a scope key (MCP auth). Needs `audit` and `https`. |
| `audit` | `false` | Send the MCP endpoints through agentgateway, which logs each tool call. |
| `mcp` | `[ ]` | `locations` prefixes that are MCP endpoints. |
| `mcpDeny` | `{ }` | Tools that agentgateway refuses for each MCP prefix. |

Without `root` and `upstream`, `/` is a 404 and only `locations` answer.

An assertion stops the build if a site has:

- both `root` and `upstream`,
- `https` without `domains`, or `https` with `address`,
- `sso` without `https`, or both `sso` and `mcpAuth`,
- `mcpAuth` without `audit` and `https`,
- `upstreamCertificate` without an https `upstream` and `domains`,
- a `from` host without a labs address, or one that publishes nothing,
- two `from` hosts that publish the same prefix, more than one whole site, or different `maxBodySize` values,
- a profile path that matches no location, a location published in a profile that the site does not have, a profile
  without locations, a combined profile with a location that is not MCP, or a profile that is both `web` and `data`,
- an `mcpAuth.hub.prefix` that is not a location.

## MCP auth

`mcpAuth` is MCP authorization (RFC 9728) for the site's `locations`. All of them go through agentgateway. Switchboard's
hub (0.9) decides each request: its check opens a path when a scope of the caller holds it, a project or a profile. A
caller brings one of these, in `Authorization`:

| Credential | Who checks it | Identity (X-MCP-Client, logs) |
|---|---|---|
| An access token from `issuer`, `aud` = `audience`, with `scope` (`sb`) | The hub asks the issuer about it (token introspection) | The person's name (`sso.names`), else the token's `sub` |
| A Switchboard scope key (`Bearer sbk_...`) | The hub, which keeps its hash | `scope:<name>` |

| Answer | When |
|---|---|
| 401, with `WWW-Authenticate: Bearer resource_metadata=...` | No token, a bad or expired token, a token without `sb`, an unknown key |
| 403 | No scope of the caller opens the path, or a token without `sb:<name>` of a user whose scopes mix the web with data or git |
| 429 | The client's address sent too many requests (Limits, Each client address), or the hub had too many failed checks |
| 503 | The hub gets no answer from the issuer. Scope keys still work. |
| 200 at `/.well-known/oauth-protected-resource/<path>` | The metadata: the issuer and the scopes to ask for. nginx answers it. |

agentgateway asks the hub (`extAuthz`) with the credential and the path, and passes its answer on. nginx adds the address
of the metadata to a 401. The edge holds no secret for it and no key of the issuer. The upstream never sees the token
or the key. A client cannot set X-MCP-Client, X-Switchboard-Scope or X-Switchboard-User: the check's answer
replaces them. Switchboard's projects (`hub.prefix`) get the scope and the user from the check.

```nix
mcpAuth = {
  # The servers put themselves in them (homelab.mcp.servers.<name>.profile).
  profiles = {
    web.web = true;
    docs.data = true;
  };
  # The host of the Switchboard gateway (modules/services/switchboard).
  hub.host = "sandbox";
};
```

| Field | Default | Meaning |
|---|---|---|
| `audience` | `mcp` | The `aud` a token must have: the Kanidm client |
| `issuer` | `homelab.web.sso.issuer` + `audience` | The issuer of the tokens. Clients are sent there. |
| `scope` | `sb` | The OAuth scope a token must hold. The hub's `portal.identity.scope`. |
| `group` | `mcp_users` | Kanidm gives `scope`, and `<scope>:<profile>` for each profile, to the members of this group ([sso/README.md](../sso/README.md)) |
| `hub.host` | none | The host of the Switchboard gateway. It gives the next two. The hub takes its `mcpBase`, profiles and issuer from this site. |
| `hub.check` | the portal of `hub.host` | The hub's scope check, on its portal listener |
| `hub.prefix` | the gateway's `prefix` + `/`, else `/sb/` | The location of Switchboard's projects, the path of the hub's `mcpBase` |

### Profiles

A profile is a named set of `locations`, for the servers outside Switchboard. A server puts itself in one where it
runs (`homelab.mcp.servers.<name>.profile`, published with the location). `paths` adds locations by hand: `*` in an
item matches any characters, `/` included.

| Field | Default | Meaning |
|---|---|---|
| `paths` | `[ ]` | More prefixes, besides the published ones. Each must match a location. |
| `combined` | `true` | Also serve its MCP endpoints as one, at `/<name>/mcp`. Tool names get the endpoint's name first: `searxng_search`. |
| `web` | `false` | Its tools read untrusted web content. |
| `data` | `false` | Its tools reach private data. |
| `description` | the name | The text in Switchboard's scope form. |

Rule: no scope mixes tools that read the web with tools that reach private data or push to git. A page that an agent
reads can then not steer either. Switchboard refuses a scope with a `web` profile or a `web` kind (the browsers) and a
`data` profile, a `data` kind or a project that pushes. The build refuses a profile with both.

`homelab.web.switchboardProfiles` gives the profiles, with each combined endpoint. The hub named by `hub.host` sets
`services.switchboard.gateway.profiles` from it, so the edge and the hub use the same paths.

### Who opens what

The owner sets it in Switchboard's portal (Scopes page), not here. Nothing on the edge or in Kanidm changes when a
scope, a key or a user changes.

| Caller | Steps |
|---|---|
| A signed-in user | 1. agentgateway asks the hub with the token and the path. 2. The hub asks Kanidm if the token is good, and whose it is. 3. It finds the user's scope that opens the path. 4. The answer's `X-Switchboard-Scope` and `X-Switchboard-User` replace the client's. |
| A scope key | 1. agentgateway asks the hub with the key and the path. 2. The hub finds the key's scope. 3. The answer's `X-Switchboard-Scope` and `X-Switchboard-User` (empty) replace the client's. |

The hub sees the path as the client asked it. A user is the token's `sub`, a UUID in Kanidm: the Scopes page lists
users by it (`kanidm person get <name>` shows it). The hub answers each request, so a removed key or scope stops at
once. So does a user's sign-in that ends at Kanidm.

### One scope for each token

A token that names no scope reaches each scope of its user. When those scopes together mix the web with data or git,
the hub refuses the token with 403 on every path. So a token must name one scope, as `sb:<name>`:

| Path | Scopes that the metadata tells the client to ask for |
|---|---|
| A path of a profile (`/docs/mcp`, `/time/mcp`) | `sb` and `sb:<profile>` |
| A project (`/sb/<project>/mcp`) | `sb` |

So make one scope on the Scopes page for each profile, with the profile's name (`web`, `docs`), and add the users to it. Each
connector then gets a token for its own profile. Use a scope key for the projects of a user who has both `web` and
`docs`.

## Limits

Each location has three limits. A site's `limits.<prefix>` comes first, then the host's `homelab.publish`, then the
default. A whole site (`upstream`) has `timeout` only, as `limits."/"` or the host's `homelab.publish.upstream.timeout`.

| Limit | Default | Where | What |
|---|---|---|---|
| `timeout` | `"1h"` | nginx, agentgateway | Longest wait for an answer, and between two parts of a streamed answer |
| `maxBodySize` | the site's | nginx | `client_max_body_size` of the location |
| `requestsPerMinute` | none | agentgateway | Requests per client per minute on one MCP route, burst included |

The MCP servers set their own (`homelab.mcp.servers.<name>`):

| Servers | `timeout` | `requestsPerMinute` |
|---|---|---|
| Switchboard's projects (REA, KiCad, the browsers) | `1h` | none: Switchboard limits sessions |
| memory, fdfdb, jlcpcb, digikey, paperless | `1h` | 120 |
| fetch, searxng, time, context7, nixos, victorialogs | `2m` | 120 |

```nix
limits."/fetch/mcp" = { timeout = "1m"; requestsPerMinute = 30; };
```

Notes:

- The rate limit has one bucket for each credential (a token or a key) on each route. A new token starts a new bucket. The probe has its
  own.
- Past the limit, agentgateway answers HTTP 200 with a JSON-RPC error, "rate limit exceeded", and
  `x-ratelimit-*` headers.
- A client's idle event stream (`GET`) closes after `timeout`. MCP clients open it again.
- An assertion stops the build if `limits` names a prefix that is not a location of the site, or gives `/` of a whole
  site another limit than `timeout`.

### Each client address

On `mcpAuth` sites, nginx also counts the requests of each client address, before the hub's check
(`config/client-rate.conf`). An IPv6 client counts by its /64.

| Limit | Value |
|---|---|
| At once | 100 requests |
| After that | 10 a second |
| Past it | 429 from nginx. The hub is not asked. |

- All `mcpAuth` sites and paths count together. The metadata (`/.well-known/`) does not count.
- Good requests count too: nginx does not know yet if a credential is good. Clients behind one address share the limit.
- The numbers stay below the hub's own limit of failed checks (Switchboard, `internal/authz/check.go`). Raise them only
  with that in mind.

## Host options

| Option | Default | Meaning |
|---|---|---|
| `homelab.web.enable` | `false` | Run nginx with the sites. |
| `homelab.web.sites` | `{ }` | The sites (above). |
| `homelab.web.sso.issuer` | none | The issuer of the `sso` clients. The SSO gateway sets it. |
| `homelab.web.sso.secretsFile` | none | The sops file with the client secrets. The SSO gateway sets it. |
| `homelab.web.sso.names` | `{ }` | A token's `sub` to the person's name, for X-MCP-Client. The SSO gateway sets it from the people's `uuid`. |
| `homelab.web.ssoClients` | read-only | The clients that `sso` sites need, `<host>-<site>`. Kanidm reads them. |
| `homelab.web.mcpScopes` | read-only | The scopes and group that `mcpAuth` sites need, by client. Kanidm reads them. |
| `homelab.web.switchboardProfiles` | read-only | The profiles that Switchboard scopes can open. The hub reads them. |
| `homelab.web.probe.enable` | `false` | Check each audited MCP endpoint and each `mcpAuth` hub on a timer (Probe). |
| `homelab.web.probe.interval` | `"5min"` | Time between two checks. |
| `homelab.web.probe.exclude` | `[ ]` | MCP prefixes not to check. `*` matches any characters. |

## Publish options

A lab host sets `homelab.publish`. The service modules fill it in. A site names the host in `from`.

| Option | Default | Meaning |
|---|---|---|
| `locations` | `{ }` | Prefix to `{ port; path; mcp; deny; timeout; maxBodySize; requestsPerMinute; }` on this host. `path` default: `/`. |
| `upstream` | `null` | The whole site on one port: `{ port; https; certificate; timeout; }`. The edge keeps idle connections to it for 30 seconds. |
| `proxies` | `[ ]` | The front door addresses, as this host sees them. `modules/virtual.nix` sets them. |
| `maxBodySize` | `null` | The largest request body the host takes. |

`config/published-headers.conf` is for the nginx of a published host. It passes on the front door's
`X-Forwarded-*` headers and the signed-in user.

## Secrets

All are in `hosts/edge/ionos-de/secrets.yaml`, except the client secrets of `sso` sites. MCP auth needs none: the
hub keeps the scope keys.

| Key | For | Format |
|---|---|---|
| `oauth2-proxy-cookie-secret` | `sso` sites | 32 bytes or more ([sso/README.md](../sso/README.md)) |
| `<host>-<site>` in `secrets/sso.yaml` | Each `sso` site | The client secret ([sso/README.md](../sso/README.md)) |

## Ports

| Port | Listens on | What |
|---|---|---|
| 80 | all, or `address` | nginx |
| 443 | all | nginx, when a site has `https` |
| 4180 and up | 127.0.0.1 | oauth2-proxy, one for each `sso` site |
| 15100 | 127.0.0.1 | agentgateway, for `audit` sites. nginx sends everything here. |
| 15101 | 127.0.0.1 | agentgateway, for the probe only, with no token check. nftables lets only the user `mcp-probe` open it. |
| 15020 | 127.0.0.1 | agentgateway statistics, for vmagent. Each series has the label `client` (X-MCP-Client) |

## Probe

`mcp-probe.timer` starts `mcp-probe.service` every `interval`. For each MCP prefix of each `audit` site, it does
these steps through agentgateway on 127.0.0.1:15101:

1. Send `initialize`.
2. Send `tools/list`, all pages.
3. End the session (`DELETE`).

For each `mcpAuth` site, it also sends the hub's check (`hub.check`) a request without a key. The hub answers 401 when
it is up. Every request to the site needs the hub, so with the hub down the whole site is down.

agentgateway names the client `mcp-probe`. That listener has no token check. Only the probe's user can open it (`config/probe-port.nft`). A
Kanidm `sub` is a UUID, a person's name (`sso.names`) may not be `mcp-probe`, and a scope is `scope:<name>`, so no other
client has that name.

| Metric | Labels | Value |
|---|---|---|
| `mcp_probe_up` | `site`, `target` | 1 if `initialize` and `tools/list` worked, else 0 |
| `mcp_probe_tools` | `site`, `target` | Number of tools listed. 0 when down. |
| `mcp_probe_seconds` | `site`, `target` | Time for the whole check of the endpoint |
| `mcp_probe_hub_up` | `site`, `hub` | 1 if the hub's check answered 401, else 0 |
| `mcp_probe_last_run_timestamp_seconds` | none | Unix time when the last run finished |

`target` is agentgateway's target name: the prefix without `/` and `/mcp`, e.g. `time`, `searxng`. Keep these names stable. Dashboards and alerts use them.

| Where | What |
|---|---|
| `/var/lib/mcp-probe/mcp.prom` | The last results, always |
| `<textfileDir>/mcp-probe.prom` | A copy for node_exporter, on hosts that set `homelab.monitoring.metrics.textfileDir` |
| Journal, `mcp-probe.service` | One line for each target: up with the tool count, or down with the error |

The MCP dashboard shows them, and `McpTargetDown` and `McpProbeStale` alert on them
([monitoring README](../monitoring/README.md#alerts)).

Run it now: `systemctl start mcp-probe`.

## Logs

The access log goes to the journal as `nginx_access`, then to the monitoring VM ([monitoring/README.md](../monitoring/README.md)).
Each line is one JSON object (`config/access-log.conf`):

| Field | Value |
|---|---|
| `site` | the Host header: the site's name, empty for scanners that send none |
| `client` | the client's address |
| `user` | on `sso` sites the signed-in user, on `mcpAuth` sites a key's scope. Else empty. |
| `method`, `path` | the request. The path only: the query string can carry a credential and is never logged |
| `status`, `bytes`, `duration` | the answer, its body size, seconds to answer |
| `agent` | the User-Agent header |

Grafana's Edge traffic dashboard reads them. In LogsQL, `| unpack_json from _msg` makes them fields:

```
SYSLOG_IDENTIFIER:nginx_access | unpack_json from _msg | filter status:>=500 | stats by (site) count()
```

agentgateway logs each MCP tool call, with the client in `mcp.client`. The full call, with arguments and result, goes
to the monitoring VM over OTLP. A shorter line goes to the journal.

## Notes

- Each `https` site sends `Strict-Transport-Security` with one day (`config/hsts.conf`), for its own name only. The
  edge's header replaces the app's. A browser keeps it until it ends, so raise it in steps.
- nginx replaces the client's `X-Forwarded-For` header. It does not append to it.
- Nothing proxied is buffered. Streams, uploads and WebSockets pass through.
- An oauth2-proxy session cookie is for one site only. Each site gets its own cookie key from the host key.
- oauth2-proxy does not log requests. The callback URL holds an authorization code.
