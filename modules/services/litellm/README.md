# litellm

LiteLLM is the gateway for LLMs in the lab. It gives one API in front of the model providers. It speaks the
Anthropic API (`/v1/messages`) and the OpenAI API. It makes virtual keys and tracks spend per key.

Claude Code and Open WebUI use it. It runs on `hosts/virtual/llm` (`llm.labs.internal`, `10.100.2.15`).

## How it works

| Part | Value |
| --- | --- |
| LiteLLM | Listens on `127.0.0.1:4001` only (`backendPort`) |
| nginx | Listens on port 4000 (`port`), streams replies, lets only `allowedClients` and the host itself in |
| Database | Local PostgreSQL `litellm`, reached by socket, in the backup (`database.enable`) |
| Secrets | `secretsFile`, a sops file read as environment variables |
| Telemetry | Off. No usage report, no price list download |

Open WebUI on the same VM can use `http://127.0.0.1:4000`.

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

4. In the host, set `homelab.litellm` (`secretsFile`, `providerKeys`, `models`, `allowedClients`).
5. Add the router rules, then deploy.

## Virtual keys

Give each client its own key. Then you can see its spend and revoke it alone. Use the master key to make one:

```sh
curl -s http://llm.labs.internal:4000/key/generate \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H "Content-Type: application/json" \
  -d '{"key_alias": "claude-code", "models": ["qwen3-coder", "glm"], "max_budget": 50}'
```

The reply holds the new `key`. Show it once, store it safely. Keep the master key for admin work only.

## Claude Code

Set these in the shell of the client:

```sh
export ANTHROPIC_BASE_URL=http://llm.labs.internal:4000
export ANTHROPIC_AUTH_TOKEN=<virtual key>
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
| No database | Set `database.enable = false`. Then only the master key works |
| Backup | The database is dumped before each restic run (`homelab.backup.postgresql`) |
