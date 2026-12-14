# litellm

LiteLLM is the gateway for LLMs in the lab. It gives one API in front of the model providers. It speaks the
Anthropic API (`/v1/messages`) and the OpenAI API. It has no database: one master key, and a token per client
checked by nginx.

Claude Code and Open WebUI use it. It runs on `hosts/virtual/llm` (`llm.labs.internal`, `10.100.2.15`).

## How it works

| Part | Value |
| --- | --- |
| LiteLLM | Listens on `127.0.0.1:4001` only (`backendPort`) |
| nginx | Listens on port 4000 (`port`), streams replies, lets only `allowedClients` and the host itself in, checks the token of each client (`clients`) |
| Secrets | `secretsFile`, a sops file: master key, provider keys, one token per client |
| State | None. The config is in Nix, so there is nothing to back up for LiteLLM |
| Telemetry | Off. No usage report, no price list download |

Open WebUI on the same VM uses `http://127.0.0.1:4000` with its own token.

## Router (MikroTik)

Add `labs: <client> to llm` (port 4000) for each client. The router is in Altirix/Mikrotik. Add the same client
address to `allowedClients` on the host.

## Set up

1. Deploy the hypervisors and install the VM ([hosts/README.md](../../../hosts/README.md#add-a-vm)).
2. Put the VM's age key in `.sops.yaml` as `&host_llm`. Uncomment `*host_llm` in the rule for
   `hosts/virtual/llm/secrets.yaml`, then re-encrypt the file:

   ```sh
   sops updatekeys hosts/virtual/llm/secrets.yaml
   ```

3. Replace the placeholder values in the secrets file:

   ```sh
   echo "sk-$(openssl rand -hex 32)"
   ```

   ```sh
   sops hosts/virtual/llm/secrets.yaml
   ```

   | Key | Value |
   | --- | --- |
   | `litellm-master-key` | The `sk-` key from above |
   | `openrouter-api-key` | The provider key. One key per name in `providerKeys` |
   | `litellm-token-<client>` | One token per name in `clients`, from `openssl rand -hex 32` |

   The file in the repository holds placeholders: `CHANGE_ME` for the keys and 63 zeros and an `a` for the tokens (a
   plain run of zeros would read as the number 0 in YAML). Replace all of
   them before the first deploy. A placeholder token is a known value.

4. In the host, set `homelab.litellm` (`secretsFile`, `providerKeys`, `models`, `clients`, `allowedClients`).
5. Add the router rules, then deploy.

## Clients and tokens

LiteLLM has one master key and no database. The nixpkgs package has no Prisma engines, so its database mode and
virtual keys do not work. nginx does the per-client check instead, like the edge does for MCP tokens
(`modules/services/web`).

| Step | What happens |
| --- | --- |
| 1 | The client sends its token: `Authorization: Bearer <token>` or `x-api-key: <token>` |
| 2 | nginx looks the token up in a map made from sops. No match: 401 |
| 3 | On a match nginx sends `Authorization: Bearer <master key>` to LiteLLM and drops `x-api-key` |
| 4 | The access log names the client (journal, `nginx_access`, on to the logs VM) |

Every client needs a token, also Open WebUI on the same host. The address list `allowedClients` is a second lock:
a client needs both. Only `127.0.0.1` is always let in. The master key never leaves the host.

### Add a client

1. Add its name to `clients` in `hosts/virtual/llm/default.nix`.
2. Add its address to `allowedClients`, and the router rule (see Router).
3. Make the token. It must be hex, because nginx matches tokens without regard to case:

   ```sh
   openssl rand -hex 32
   ```

4. Store it as `litellm-token-<client>`:

   ```sh
   sops hosts/virtual/llm/secrets.yaml
   ```

5. Deploy `llm`. Give the token to the client (see Claude Code).

### Revoke a client

Remove its name from `clients` and deploy. Remove its secret from the sops file too.

### Budgets

The gateway has no budgets and no spend per client. Set spend caps at the provider, for example a credit limit on the
OpenRouter key. The access log shows who made how many requests.

### Loop guard

A client that loops can burn the provider budget fast, and the gateway will not stop it. The provider cap is the
guard. Check the access log for one client with a very high request rate.

## Claude Code

Set these in the shell of the client. `ANTHROPIC_AUTH_TOKEN` is sent as `Authorization: Bearer`. A client that uses
`ANTHROPIC_API_KEY` (the Anthropic SDK) sends `x-api-key`, which the gateway accepts too:

```sh
export ANTHROPIC_BASE_URL=http://llm.labs.internal:4000
export ANTHROPIC_AUTH_TOKEN=<token of this client>
```

Claude Code asks for its tier models by name. Map each tier to a `model_name` from `models`:

```sh
export ANTHROPIC_DEFAULT_OPUS_MODEL=glm
export ANTHROPIC_DEFAULT_SONNET_MODEL=qwen3-coder
export ANTHROPIC_DEFAULT_HAIKU_MODEL=deepseek
```

Or pick one model for a session: `claude --model qwen3-coder`.

## Prompt hook

`homelab.litellm.promptHook` runs the hook of Altirix/agent-config on the gateway. It adds the shared additions to the
last user message of each request, so API-key clients get them too. Tool results are skipped. On any error the
request goes through unchanged.

| Option | Meaning |
| --- | --- |
| `enable` | Off by default. |
| `package` | The `enhance-prompt` package of agent-config. The host sets it. |
| `rewriteModel` | A `model_name` that rewrites each prompt. `null`: no rewrite. |

How it is loaded: the module adds `callbacks: agent_config_hook.proxy_handler_instance` to `litellm_settings` and puts
the adapter directory on `PYTHONPATH`. LiteLLM looks for the file next to `config.yaml` first. That is the Nix store, so
it falls back to a normal import, which `PYTHONPATH` answers.

With `rewriteModel`, the hook calls LiteLLM on `127.0.0.1:4001` with the master key (`AGENT_CONFIG_REWRITE_KEY` in the
sops template). The call carries `X-Agent-Config-Skip`, so the hook does not run on it. Use a cheap model, and note the
rewrite adds one call before every prompt.

Clients that run their own hook (Claude Code on the workstation, [modules/system/agents](../../system/agents/README.md))
should not turn on both, or the additions appear twice.

## Notes

| Topic | Fact |
| --- | --- |
| Models | Add one in the host's `homelab.litellm.models`. Deploy. LiteLLM restarts |
| Tokens | Hex only. nginx map matching ignores case, so a mixed case token would not be unique |
| Both headers | If a request has a valid `x-api-key` and a wrong `Authorization`, the `x-api-key` counts |
| Streaming | `proxy_http_version 1.1`, no buffering, 1 hour timeouts (`config/proxy.conf`) |
