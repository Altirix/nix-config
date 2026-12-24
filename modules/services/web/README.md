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
| `oauth2-proxy.nix` | Sign-in for `sso` sites, token checks for `oauth` sites |
| `agentgateway.nix` | The audit of MCP tool calls on `audit` sites |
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
| `tokens` | `null` | Clients with a bearer token each. `locations` answer 401 without a token. A list, or client to profile names. |
| `profiles` | `{ }` | Named groups of `locations` prefixes for `tokens` clients (Profiles). |
| `sso` | `null` | Kanidm sign-in in front of the site. `true`, or `{ title; groups; }`. `groups` default: `[ "web_users" ]`. |
| `oauth` | `false` | `locations` need an OAuth access token (RFC 9728). No site uses it yet. |
| `audit` | `false` | Send the MCP endpoints through agentgateway, which logs each tool call. |
| `mcp` | `[ ]` | `locations` prefixes that are MCP endpoints. |
| `mcpDeny` | `{ }` | Tools that agentgateway refuses for each MCP prefix. |

Without `root` and `upstream`, `/` is a 404 and only `locations` answer.

An assertion stops the build if a site has:

- both `root` and `upstream`,
- `https` without `domains`, or `https` with `address`,
- `oauth` or `sso` without `https`,
- more than one of `tokens`, `oauth` and `sso`,
- `upstreamCertificate` without an https `upstream` and `domains`,
- a `from` host without a labs address, or one that publishes nothing,
- two `from` hosts that publish the same prefix, more than one whole site, or different `maxBodySize` values,
- a client in `tokens` with a profile that `profiles` does not define,
- a `profiles` item that matches no location.

## Profiles

A profile is a named list of `locations` prefixes. `*` in an item matches any characters, `/` included. Give
`tokens` as client to profile names, and each client reaches only the locations of its profiles.

```nix
profiles = {
  web = [ "/fetch/mcp" "/playwright-*/mcp" ];
  docs = [ "/nixos/mcp" "/memory/*" ];
};
tokens = {
  agent = [ "web" "docs" ];
  laptop = [ "docs" ];
};
```

| Layer | What it does with a location outside the client's profiles |
|---|---|
| nginx | Answers 403. A map of client and prefix to allow (`config/token-scope-map.conf`). |
| agentgateway | Refuses the request (`audit` sites). Each route has a CEL rule on the `x-web-user` header. |

Two layers: agentgateway still refuses if the nginx map lets too much through.

`tokens` as a list gives each client every location, as before profiles.

Rule: no profile mixes tools that read the web (fetch, search, browsers) with tools that push to git (KiCad
projects). A page that an agent reads can then not steer a push. A client can have both kinds of profile, but give
that only to a client you trust with both.

## Add a client

1. Make a token: `openssl rand -hex 32`.
2. Add it to the host's secrets as `<site>-token-<client>`, e.g. `sops hosts/edge/ionos-de/secrets.yaml`, then
   `mcp-token-bench: <hex>`.
3. Add the client to the site's `tokens`, with its profiles: `bench = [ "hw" "docs" ];`.
4. Deploy the host. nginx reloads with the new token.
5. Give the token to the client only. Check that the access log names it: `journalctl -t nginx_access`.

| Item | Rule |
|---|---|
| Secret name | `<site>-token-<client>`, e.g. `mcp-token-bench` |
| Format | 64 hex characters. `tests/secret-formats.toml` checks each `-token-` key already. |
| New pattern | Add a rule to `tests/secret-formats.toml` only for a secret name that no rule matches. |
| Client name | Lower case letters, digits and `-`. It shows in the access log and in agentgateway's log. |

The host does not build if the secret is missing. A client with no profiles reaches nothing.

OAuth is the next step. `oauth` sites take Kanidm access tokens in place of bearer tokens, and the log names the
user. The option is ready, and no site uses it yet. Keep `tokens` until clients can sign in with OAuth.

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
| fetch, searxng, time, context7, nixos, victorialogs | `2m` | 120 |
| playwright-chromium, playwright-firefox (Switchboard) | `11m` | 120 |

```nix
limits."/fetch/mcp" = { timeout = "1m"; requestsPerMinute = 30; };
```

Notes:

- The rate limit has one bucket for each client (`X-Web-User`) on each route. The probe has its own.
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
| `homelab.web.oauth.issuer` | none | The issuer for `oauth` sites. |
| `homelab.web.oauth.clientId` | none | The client whose access tokens open `oauth` sites. |
| `homelab.web.oauth.scopes` | `[ "openid" ]` | The scopes that `oauth` sites tell clients to ask for. |
| `homelab.web.oauth.extraIssuers` | `{ }` | More issuers whose tokens count, issuer to client id. |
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

All are in `hosts/edge/ionos-de/secrets.yaml`, except the client secrets of `sso` sites.

| Key | For | Format |
|---|---|---|
| `<site>-token-<client>` | Each client in `tokens` | Hex. Make one with `openssl rand -hex 32`. |
| `oauth2-proxy-cookie-secret` | `sso` and `oauth` sites | 32 bytes or more ([sso/README.md](../sso/README.md)) |
| `<host>-<site>` in `secrets/sso.yaml` | Each `sso` site | The client secret ([sso/README.md](../sso/README.md)) |

The host does not build if a token secret is missing.

To revoke a token, remove the client from `tokens` and remove its secret. To rotate a token, edit the secret only.

## Ports

| Port | Listens on | What |
|---|---|---|
| 80 | all, or `address` | nginx |
| 443 | all | nginx, when a site has `https` |
| 4180 and up | 127.0.0.1 | oauth2-proxy, one for each `sso` site, and one for all `oauth` sites |
| 15100 | 127.0.0.1 | agentgateway, for `audit` sites |
| 15020 | 127.0.0.1 | agentgateway statistics, for vmagent. Each series has the label `client` (X-Web-User) |

## Probe

`mcp-probe.timer` starts `mcp-probe.service` every `interval`. For each MCP prefix of each `audit` site, it does
these steps through agentgateway on 127.0.0.1:15100:

1. Send `initialize`.
2. Send `tools/list`, all pages.
3. End the session (`DELETE`).

agentgateway sees the client `mcp-probe`. Each route lets it in, whatever the `profiles`. No token client can have
that name.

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
| `user` | on `tokens`, `oauth` and `sso` sites only: the token's client or the signed-in user, empty when refused |
| `method`, `path` | the request. The path only: the query string can carry a credential and is never logged |
| `status`, `bytes`, `duration` | the answer, its body size, seconds to answer |
| `agent` | the User-Agent header |

Grafana's Edge traffic dashboard reads them. In LogsQL, `| unpack_json from _msg` makes them fields:

```
SYSLOG_IDENTIFIER:nginx_access | unpack_json from _msg | filter status:>=500 | stats by (site) count()
```

agentgateway logs each MCP tool call. The full call, with arguments and result, goes to the monitoring VM over OTLP. A
shorter line goes to the journal.

## Notes

- nginx replaces the client's `X-Forwarded-For` header. It does not append to it.
- `locations` are not buffered. Streams, uploads and WebSockets pass through.
- An oauth2-proxy session cookie is for one site only. Each site gets its own cookie key from the host key.
- oauth2-proxy does not log requests. The callback URL holds an authorization code.
