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
| `agentgateway.nix` | The audit of MCP tool calls on `audit` sites, and the token check of `mcpAuth` sites |
| `probe.nix` | A timer that checks each audited MCP endpoint (`scripts/mcp-probe.py`) |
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
| `default` | `false` | Answer requests that no other site claims. |
| `maxBodySize` | `null` | nginx `client_max_body_size`, e.g. `"1g"`. |
| `limits` | `{ }` | Limits of single `locations`, over what the `from` hosts publish (Limits). |
| `sso` | `null` | Kanidm sign-in in front of the site. `true`, or `{ title; groups; }`. `groups` default: `[ "web_users" ]`. |
| `mcpAuth` | `null` | `locations` need an OAuth access token or a Switchboard scope key (MCP auth). Needs `audit` and `https`. |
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
- a profile path that matches no location, a combined profile with a location that is not MCP, or a profile that is
  both `web` and `data`,
- a `scopeKeys.projects` prefix that is not a location.

## MCP auth

`mcpAuth` is MCP authorization (RFC 9728) for the site's `locations`. All of them go through agentgateway. A request
needs one of these:

| Credential | Who checks it | Identity (X-MCP-Client, logs) |
|---|---|---|
| An access token from `issuer`, `aud` = `audience`, with the scope of a profile that holds the location | agentgateway, offline, with the issuer's keys (`jwks`) | The token's `sub` |
| A Switchboard scope key (`Bearer sbk_...`), when `scopeKeys` is set | nginx asks the hub (`scopeKeys.check`), then agentgateway takes the scope | `scope:<name>` |

| Answer | When |
|---|---|
| 401, with `WWW-Authenticate: Bearer resource_metadata=...` | No token, a bad or expired token, an unknown key |
| 403 | A good token without the scope, or a key whose scope does not open the path |
| 200 at `/.well-known/oauth-protected-resource/<path>` | The metadata: the issuer and the scopes. agentgateway answers it. |

The upstream never sees the token or the key. A client cannot set X-MCP-Client or X-Switchboard-Scope: nginx and
agentgateway replace them.

```nix
mcpAuth = {
  issuer = "https://auth.example.com/oauth2/openid/mcp";
  audience = "mcp";
  jwks = "https://auth.example.com/oauth2/openid/mcp/public_key.jwk";
  profiles = {
    web = { paths = [ "/searxng/mcp" "/playwright-*/mcp" ]; web = true; };
    docs = { paths = [ "/nixos/mcp" "/memory/*" ]; data = true; };
    projects = { paths = [ "/lab/*" ]; combined = false; key = false; };
  };
  scopeKeys = {
    check = "http://192.0.2.12:8402/_scope/check";
    projects."/lab/" = "/hub/";
  };
};
```

### Profiles

A profile is a named list of `locations` prefixes. `*` in an item matches any characters, `/` included.

| Field | Default | Meaning |
|---|---|---|
| `paths` | none | The prefixes. Each must match a location. |
| `scope` | `mcp:<name>` | The OAuth scope that opens it. Kanidm gives it to the members of `mcp_<name>` ([sso/README.md](../sso/README.md)). |
| `combined` | `true` | Also serve its MCP endpoints as one, at `/<name>/mcp`. Tool names get the endpoint's name first: `searxng_search`. |
| `key` | `true` | A scope key can open it: it is a profile in Switchboard's scope form. |
| `web` | `false` | Its tools read untrusted web content. |
| `data` | `false` | Its tools reach private data. |
| `description` | the name | The text in Switchboard's scope form. |

Rule: no profile mixes tools that read the web with tools that reach private data or push to git. A page that an
agent reads can then not steer either. Switchboard refuses a scope with a `web` profile and a `data` profile or a
project. The build refuses a profile with both.

`homelab.web.switchboardProfiles` gives the profiles with `key`. The hub sets `services.switchboard.gateway.profiles`
from it, so the edge and the hub use the same paths.

### Scope keys

Switchboard's portal makes the keys: one for each project, or one for each scope (a set of projects and profiles).
Nothing on the edge changes when a key is made, changed or removed.

1. The client sends `Authorization: Bearer sbk_...`.
2. nginx asks the hub's check (`config/scope-server.conf`), with the path in `X-Original-URI`. A path under a
   `scopeKeys.projects` prefix goes as the hub's path, e.g. `/lab/p1/mcp` as `/hub/p1/mcp`.
3. The hub answers 200 and the scope, or 401, or 403. nginx keeps each answer 30 seconds.
4. nginx sends the scope to agentgateway in `X-Switchboard-Scope`. agentgateway's `-key` route takes it, with no
   token.
5. For a project prefix, agentgateway sends the scope on. Switchboard's gateway checks it again.

A removed key stops within 30 seconds.

### Signing keys

A `jwks` URL is fetched to `/var/lib/mcp-jwks/<site>.json` at boot and each hour (`mcp-jwks.timer`,
`scripts/mcp-jwks.sh`). New keys restart agentgateway. A failed fetch keeps the last keys. agentgateway does not
start before the first fetch works. A `jwks` that starts with `/` is a file, used as it is.

## Limits

Each location has three limits. A site's `limits.<prefix>` comes first, then the host's `homelab.publish`, then the
default.

| Limit | Default | Where | What |
|---|---|---|---|
| `timeout` | `"1h"` | nginx, agentgateway | Longest wait for an answer, and between two parts of a streamed answer |
| `maxBodySize` | the site's | nginx | `client_max_body_size` of the location |
| `requestsPerMinute` | none | agentgateway | Requests per client per minute on one MCP route, burst included |

The MCP servers set their own (`homelab.mcp.servers.<name>`):

| Servers | `timeout` | `requestsPerMinute` |
|---|---|---|
| KiCad, REA (Switchboard), memory, fdfdb, jlcpcb, digikey, paperless | `1h` | 120 |
| fetch, searxng, time, context7, nixos | `2m` | 120 |
| playwright-chromium, playwright-firefox (Switchboard) | `11m` | 120 |

```nix
limits."/fetch/mcp" = { timeout = "1m"; requestsPerMinute = 30; };
```

Notes:

- The rate limit has one bucket for each client (the token's `sub`, or the scope) on each route. The probe has its
  own.
- Past the limit, agentgateway answers HTTP 200 with a JSON-RPC error, "rate limit exceeded", and
  `x-ratelimit-*` headers.
- A client's idle event stream (`GET`) closes after `timeout`. MCP clients open it again.
- An assertion stops the build if `limits` names a prefix that is not a location of the site.

## Host options

| Option | Default | Meaning |
|---|---|---|
| `homelab.web.enable` | `false` | Run nginx with the sites. |
| `homelab.web.sites` | `{ }` | The sites (above). |
| `homelab.web.sso.issuer` | none | The issuer of the `sso` clients. The SSO gateway sets it. |
| `homelab.web.sso.secretsFile` | none | The sops file with the client secrets. The SSO gateway sets it. |
| `homelab.web.ssoClients` | read-only | The clients that `sso` sites need, `<host>-<site>`. Kanidm reads them. |
| `homelab.web.mcpScopes` | read-only | The scopes that `mcpAuth` sites need, client to profile to scope. Kanidm reads them. |
| `homelab.web.switchboardProfiles` | read-only | The profiles that scope keys can open. The Switchboard hub reads them. |
| `homelab.web.probe.enable` | `false` | Check each audited MCP endpoint on a timer (Probe). |
| `homelab.web.probe.interval` | `"5min"` | Time between two checks. |
| `homelab.web.probe.exclude` | `[ ]` | MCP prefixes not to check. `*` matches any characters. |

## Publish options

A lab host sets `homelab.publish`. The service modules fill it in. A site names the host in `from`.

| Option | Default | Meaning |
|---|---|---|
| `locations` | `{ }` | Prefix to `{ port; path; mcp; deny; timeout; maxBodySize; requestsPerMinute; }` on this host. `path` default: `/`. |
| `upstream` | `null` | The whole site on one port: `{ port; https; certificate; }`. |
| `proxies` | `[ ]` | The front door addresses, as this host sees them. `modules/virtual.nix` sets them. |
| `maxBodySize` | `null` | The largest request body the host takes. |

`config/published-headers.conf` is for the nginx of a published host. It passes on the front door's
`X-Forwarded-*` headers and the signed-in user.

## Secrets

All are in `hosts/edge/ionos-de/secrets.yaml`, except the client secrets of `sso` sites. `mcpAuth` needs none: the
issuer's keys are public, and the hub keeps the scope keys.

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
| 15101 | 127.0.0.1 | agentgateway, for the probe only, with no token check |
| 15020 | 127.0.0.1 | agentgateway statistics, for vmagent. Each series has the label `client` (X-MCP-Client) |

## Probe

`mcp-probe.timer` starts `mcp-probe.service` every `interval`. For each MCP prefix of each `audit` site, it does
these steps through agentgateway on 127.0.0.1:15101:

1. Send `initialize`.
2. Send `tools/list`, all pages.
3. End the session (`DELETE`).

agentgateway names the client `mcp-probe`. That listener has no token check, and nginx never sends anything to it. A
Kanidm `sub` is a UUID and a scope is `scope:<name>`, so no other client has that name.

| Metric | Labels | Value |
|---|---|---|
| `mcp_probe_up` | `site`, `target` | 1 if `initialize` and `tools/list` worked, else 0 |
| `mcp_probe_tools` | `site`, `target` | Number of tools listed. 0 when down. |
| `mcp_probe_seconds` | `site`, `target` | Time for the whole check of the endpoint |
| `mcp_probe_last_run_timestamp_seconds` | none | Unix time when the last run finished |

`target` is agentgateway's target name: the prefix without `/` and `/mcp`, e.g. `time`, `playwright-chromium`,
`rea`. Keep these names stable. Dashboards and alerts use them.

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
| `user` | on `sso` sites the signed-in user, on sites with `scopeKeys` the key's scope. Else empty. |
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

- nginx replaces the client's `X-Forwarded-For` header. It does not append to it.
- `locations` are not buffered. Streams, uploads and WebSockets pass through.
- An oauth2-proxy session cookie is for one site only. Each site gets its own cookie key from the host key.
- oauth2-proxy does not log requests. The callback URL holds an authorization code.
