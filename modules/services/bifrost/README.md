# bifrost

Bifrost is the gateway for LLMs in the lab. It gives one API in front of the model providers. It speaks the
Anthropic API (`/anthropic/v1/messages`) and the OpenAI API (`/v1/chat/completions`). Each client has its own
virtual key. Each key can have a budget, a rate limit and a model list.

Claude Code, the agents on dev and Open WebUI use it. It runs on `hosts/virtual/llm` (`llm.labs.internal`, `10.100.2.15`).

## How it works

| Part | Value |
| --- | --- |
| Bifrost | Listens on `127.0.0.1:4001` only (`backendPort`). Package and service from nixpkgs (`services.bifrost`, 2.3.2) |
| nginx | Listens on port 4000 (`port`), streams replies, lets only `allowedClients` and the host itself in. Forwards the inference paths only (next table) |
| Client check | Bifrost, not nginx. A request without a valid virtual key gets 401 |
| Secrets | `secretsFile`, a sops file: setup token, provider keys, one virtual key per client |
| Config | `config.json`, made from Nix on every start. Nix wins (`source_of_truth`) |
| State | SQLite in `/var/lib/bifrost`: budget and rate limit counters, request log (7 days, no prompts). Nothing to back up, see Backups |
| Telemetry | Off, see Telemetry |

### Paths

| Client uses | Path on port 4000 | Notes |
| --- | --- | --- |
| Claude Code | `/anthropic/v1/messages` | `ANTHROPIC_BASE_URL=http://llm.labs.internal:4000/anthropic` |
| Open WebUI, delegate-mcp | `/v1/chat/completions`, `/v1/responses`, `/v1/embeddings`, `/v1/models` | Base URL `http://llm.labs.internal:4000/v1` |
| OpenAI SDK with the OpenAI integration | `/openai/v1/...` | Same as `/v1`, other path style |
| Anyone | Everything else: 404 from nginx | Admin UI, `/api`, `/metrics`, `/mcp`, files, batches. `/metrics` is open on localhost only, for vmagent |

Models are named `<provider>/<model>`, for example `openrouter/qwen/qwen3-coder`. `GET /v1/models` lists the models
that the key may use.

## Router (MikroTik)

Set `homelab.dials.llm` on each client, and `homelab-router apply` makes the rule `nix-config: labs: <client> to llm`
([modules/networking/router/README.md](../../networking/router/README.md)). Add the client's address to
`allowedClients` on the host.

## Set up

1. Deploy the hypervisors and install the VM ([hosts/README.md](../../../hosts/README.md#add-a-vm)).
2. Put the VM's age key in `.sops.yaml` as `&host_llm`. Uncomment `*host_llm` in the rule for
   `hosts/virtual/llm/secrets.yaml`, then re-encrypt the file:

   ```sh
   sops updatekeys hosts/virtual/llm/secrets.yaml
   ```

3. Replace the placeholder values in the secrets file:

   ```sh
   echo "sk-bf-$(openssl rand -hex 32)"
   ```

   ```sh
   sops hosts/virtual/llm/secrets.yaml
   ```

   | Key | Value |
   | --- | --- |
   | `bifrost-setup-token` | `openssl rand -hex 32`. The password of the admin UI |
   | `openrouter-api-key` | The provider key. One key per name in `providerKeys` |
   | `bifrost-key-<client>` | One virtual key per client in `clients`: `sk-bf-` and `openssl rand -hex 32` (70 characters) |

   The file in the repository holds placeholders: `CHANGE_ME` for the provider key, and 63 zeros and an `a` for the
   rest (a plain run of zeros would read as the number 0 in YAML), with `sk-bf-` before the virtual keys. Replace all
   of them before the first deploy. A placeholder key is a known value.

   The virtual keys must start with `sk-bf-`. Bifrost takes a credential in `Authorization` or `x-api-key` for a
   virtual key only with that prefix.

4. In the host, set `homelab.bifrost` (`secretsFile`, `providerKeys`, `providers`, `clients`, `allowedClients`).
5. Add the router rules, then deploy.

## Providers and models

`providers` is the `providers` section of Bifrost's `config.json`, a set of provider name to settings. Name each
provider key as `env.<NAME>` and list `<NAME>` in `providerKeys`. The module checks this. The `models` of a key are
the models it serves, so a client can use no other.

| Provider | How |
| --- | --- |
| OpenRouter | `providers.openrouter.keys = [{ name = "default"; value = "env.OPENROUTER_API_KEY"; models = [ "qwen/qwen3-coder" ]; }]`. Clients ask for `openrouter/qwen/qwen3-coder` |
| Anthropic, OpenAI and others | Same shape under their name, for example `providers.anthropic` |
| A server with an OpenAI compatible API | `providers.local = { keys = [{ name = "none"; value = "unused"; models = [ "*" ]; }]; network_config.base_url = "http://192.0.2.20:8000"; custom_provider_config.base_provider_type = "openai"; }` |

Anything else in `config.json` goes in `extraSettings`. The full list is in the Bifrost docs
(`docs/deployment-guides/config-json`) and `transports/config.schema.json` in its source.

## Clients and keys

| Step | What happens |
| --- | --- |
| 1 | The client sends its virtual key: `Authorization: Bearer sk-bf-...` or `x-api-key: sk-bf-...` |
| 2 | nginx passes the request on if the path is an inference path and the address is in `allowedClients` |
| 3 | Bifrost looks the key up. No key: 401. Unknown or revoked key: 401. Model not allowed: 403 |
| 4 | Bifrost checks the rate limit (429) and the budget (402) of the key |
| 5 | The request log names the client (`virtual_key_name`) |

`client.enforce_auth_on_inference` is `true` in the config, so there is no way in without a key. The keys come from
the environment file (`env.BIFROST_KEY_<CLIENT>`), never from the Nix store. Every client needs a key, also Open
WebUI on the same host. The address list `allowedClients` is a second lock: a client needs both. Only `127.0.0.1` is
always let in.

### Add a client

1. Add its name to `clients` in `hosts/virtual/llm/default.nix`. Add its address to `allowedClients`, and the router
   rule (see Router).
2. Make the key:

   ```sh
   echo "sk-bf-$(openssl rand -hex 32)"
   ```

3. Store it as `bifrost-key-<client>`:

   ```sh
   sops hosts/virtual/llm/secrets.yaml
   ```

4. Deploy `llm`. Give the key to the client (see Claude Code).

### Revoke a client

Remove its name from `clients` and deploy. Bifrost deletes the key from its database at that start, so the key
stops working then. Remove its secret from the sops file too.

### Budgets and rate limits

`clients` can be a list of names or a set. With a set, each client can have limits. Both default to `null` (no cap).

```nix
homelab.bifrost.clients = {
  open-webui = { };
  dev = {
    budget = { limit = 20.0; duration = "1M"; };           # US dollars per month
    rateLimit = { requests = 600; tokens = 2000000; duration = "1h"; };
    models = [ "qwen/qwen4-35b-a3b" "deepseek/deepseek-v4.1-flash" ];
  };
};
```

| Option | Meaning | When the cap is hit |
| --- | --- | --- |
| `budget.limit`, `budget.duration` | Dollars per period. Periods: `30s`, `5m`, `1h`, `1d`, `1w`, `1M`, `1Y` | 402, until the period ends |
| `rateLimit.requests`, `.tokens`, `.duration` | Requests and tokens (input and output) per period | 429, until the period ends |
| `models` | Models the client may use at every provider. `*` is all, `regex:<RE2>` is a pattern | 403 |

A looping agent hits the rate limit first, so set one on every client that runs an agent.

Things to know:

- The budget counts the cost the provider reports in its reply (OpenRouter does). A provider that reports none counts
  as free. Bifrost normally gets prices from `getbifrost.ai`, which is off here (see Telemetry). For such a provider
  use a rate limit, or add prices with `extraSettings` (`governance.pricing_overrides`).
- The check comes after the request: a request that goes over the budget is paid, the next one gets 402.
- Counters are in SQLite and survive a restart and a deploy. A changed limit in Nix applies at the next start, the
  count stays. A budget removed from Nix can need a second start to leave the database, it stops counting at the first.
- Bifrost 2.3.2 keeps a removed rate limit while the client keeps its budget (or the other way round). To drop one
  cap of a client, set a very high limit instead. Removing the whole client, or every cap of every client, works.
- The first period starts when the budget is first made, not at a calendar date.

## Claude Code

Set these in the shell of the client. `ANTHROPIC_AUTH_TOKEN` is sent as `Authorization: Bearer`. A client that uses
`ANTHROPIC_API_KEY` (the Anthropic SDK) sends `x-api-key`, which the gateway accepts too:

```sh
export ANTHROPIC_BASE_URL=http://llm.labs.internal:4000/anthropic
export ANTHROPIC_AUTH_TOKEN=<virtual key of this client>
```

`homelab.agents.anthropicBaseUrl` ([modules/system/agents](../../system/agents/README.md)) holds this URL for dev.

Claude Code asks for its tier models by name. Map each tier to a model of the gateway:

```sh
export ANTHROPIC_DEFAULT_OPUS_MODEL=openrouter/z-ai/glm-5.3
export ANTHROPIC_DEFAULT_SONNET_MODEL=openrouter/deepseek/deepseek-v4.1-flash
export ANTHROPIC_DEFAULT_HAIKU_MODEL=openrouter/qwen/qwen4-35b-a3b
```

Or pick one model for a session: `claude --model openrouter/qwen/qwen4-35b-a3b`.

Bifrost turns an Anthropic request for an OpenRouter model into a call to the OpenRouter Responses API
(`/v1/responses`). Test it with Claude Code once after a deploy, before you rely on it.

## Admin UI

The UI shows the request log, cost per client and the counters. nginx does not forward it. Bifrost has no admin
account here. Its `/api` and UI are locked until you give the setup token (`bifrost-setup-token`).

1. Open a tunnel from your PC:

   ```sh
   ssh -L 4001:127.0.0.1:4001 admin@llm.labs.internal
   ```

2. Open `http://localhost:4001`. Enter the setup token when asked. The token also works as a header for the API:
   `X-Bifrost-Setup-Token: <token>`.

Change nothing in the UI. The config is in Nix, and the next start puts the Nix values back (only counters are
kept). The UI shows a version banner that the browser fetches from `getbifrost.ai`, and its news tray makes the
gateway fetch RSS feeds when you open it. Both are your browser or your click, never the gateway on its own.

## Telemetry

Bifrost has these ways to send data out. All are off:

| What | Default | Here |
| --- | --- | --- |
| Price list and model parameters from `getbifrost.ai`, at start and every 24 hours | On | `framework.pricing` points at an empty local file |
| MCP catalog from `getbifrost.ai` | On | `mcp_library_sync_interval = 0` |
| Plugin `telemetry` (Prometheus `/metrics`, local only) | On | On, no push gateway. vmagent reads `/metrics` on localhost ([monitoring](../monitoring/README.md)) |
| Plugins `maxim`, `otel`, `semantic_cache` | Off unless listed | Not listed |
| Request and response content in the log | On | `disable_content_logging = true` |
| Provider key from the client (`x-bf-direct-key`) | Off | `allow_direct_keys = false` |

We found no analytics or crash reporting in the source. We checked a run of 35 seconds with `strace`: the only connection was
to the test provider. What stays: Bifrost asks each provider for its model list at start and every hour. That goes
to the provider, with its key.

## Backups

None. The config is in Nix and the keys are in sops. The SQLite files hold counters and a 7 day log. If they are lost,
Bifrost makes them again, and the counters start at zero.

## Prompt hook

The old gateway ran the agent-config hook on every request. Bifrost plugins are Go, so the hook is gone from the
gateway. Prompt additions stay in the client hooks (Claude Code on dev,
[modules/system/agents](../../system/agents/README.md)). Clients that run no hook of their own get no additions. A Go
plugin (`.so`, listed under `plugins` in `extraSettings`) could bring the hook back later.

## Notes

| Topic | Fact |
| --- | --- |
| Models | Add one to `models` of a provider key in the host. Deploy. Bifrost restarts |
| Keys | Start with `sk-bf-`. 70 characters, hex after the prefix. The lint checks the length |
| Both headers | `x-bf-vk` is read first, then `Authorization`, then `x-api-key` |
| Streaming | `proxy_http_version 1.1`, no buffering, 1 hour timeouts (`config/proxy.conf`) |
| Log | `journalctl -u bifrost` for the service, `nginx_access` for nginx. Which client made which request: the UI |
