# agents

This module sets up the coding agents (Claude Code) on dev, where T3 Code runs them
(`homelab.agents.enable` in `hosts/virtual/dev`, see [../../services/code/README.md](../../services/code/README.md)). No agent
runs on your PC or in the WSL distro: you reach them through T3 Code. It uses the shared setup from Altirix/agent-config, and the
`delegate-mcp` and `narsil-mcp` servers from Altirix/nix-packages.

## What it installs

| Part | Where | Use |
| --- | --- | --- |
| `enhance-prompt` | `PATH` | Adds the shared additions to each prompt. Optional rewrite by a gateway model. |
| `delegate-mcp` | `PATH` | MCP server. Hands bulk reading, code search and draft patches to cheaper models on the gateway. |
| `narsil-mcp` | `PATH` (`codeIndex`) | MCP server. A code index: symbols, references, call graph. delegate-mcp's `agent` uses it too. |
| `rtk` | `PATH` (`rtk`) | Shortens shell command output before the agent reads it. `RTK_TELEMETRY_DISABLED=1` and `RTK_SUPPRESS_HOOK_WARNING=1` are set. Do not run `rtk init`: the hook is in the managed settings. |
| `python3` | `PATH` | For the scripts of the `ui-ux-pro-max` skill. |
| Claude Code hooks | `/etc/claude-code/managed-settings.json` | `enhance-prompt --format claude-hook` on every prompt. With `rtk`: `rtk hook claude` before every Bash command. |
| Shared instructions | `/etc/claude-code/CLAUDE.md` | The `AGENTS.md` of agent-config. |
| Skills | `~/.claude/skills/<name>` | One link for each skill in `lib.skills` of agent-config (its `skills/` and the upstream skills it selects), to `/etc/claude-code/skills/<name>`. Made only if the name is free: a skill of your own is never replaced. New skills appear after `nix flake update agent-config`. |

The two `/etc/claude-code` paths are the system-wide "managed" paths that Claude Code documents for Linux. We did
not test them against a running Claude Code. If the hook does not run, check this first.

## Options

| Option | Default | Meaning |
| --- | --- | --- |
| `enable` | off | Turns the module on. |
| `user` | none, dev sets `code` | Owner of `~/.claude`. |
| `gatewayHost` | `llm` | Host that runs Bifrost. |
| `gateway` | labs address and port of `gatewayHost`, with `/v1` | Base URL of the OpenAI compatible API of the gateway. Models are named `<provider>/<model>`. |
| `anthropicBaseUrl` | the same, with `/anthropic` | Read only. Value of `ANTHROPIC_BASE_URL` for Claude Code. The module sets no environment: the key is a secret, you set `ANTHROPIC_AUTH_TOKEN` yourself |
| `keyFile` | `~/.config/agents/bifrost-key` | This client's gateway key (`bifrost-key-dev`). A plain file, mode 600. |
| `delegate.defaultModel` | `openrouter/qwen/qwen4-35b-a3b` | Model for `delegate-mcp` when the agent names none. `null`: the agent must name one. |
| `delegate.privateModels` | `[ ]` | Models that stay in the lab. `private` calls use only these. |
| `delegate.fallbackModels` | `openrouter/z-ai/glm-5.3:free`, then `openrouter/deepseek/deepseek-v4.1-flash` | Models delegate-mcp tries in order when the chosen one is rate limited or down. |
| `codeIndex` | on | Installs `narsil-mcp` and gives delegate-mcp's `agent` its symbol tools. |
| `rtk` | on | Installs `rtk` and its Claude Code hook. |
| `rewrite.model` | `null` | Gateway model that rewrites prompts. `null`: no rewrite. |

The build checks each model in `delegate` and `rewrite.model`. Its provider must be on `gatewayHost`, and a key of
that provider must list the model in `models` (or `"*"`). Add a model on the llm host first, then use it here.

## Set up

1. Make the gateway key of this host, `bifrost-key-dev`, in the llm host's secrets
   ([../../services/bifrost/README.md](../../services/bifrost/README.md#add-a-client), client name `dev`). The llm
   host lets dev's address through (`allowedClients`).
2. Write the key to the key file on dev, as the `code` user
   ([../../services/code/README.md](../../services/code/README.md), Set up, step 3).
3. Deploy llm and dev (`homelab-deploy`, see the top-level README).
4. Add the MCP servers once, on dev. The module does not do this:

   ```sh
   sudo -u code -i claude mcp add --scope user delegate -- delegate-mcp
   ```

   ```sh
   sudo -u code -i claude mcp add --scope user narsil -- narsil-mcp --git --call-graph --persist --preset balanced
   ```

   narsil indexes the project Claude Code runs in. The first index of a large project takes a while. The index is
   kept in `~/.cache/narsil-mcp` and shared with delegate-mcp's own narsil.

## Turn on prompt rewriting

1. Pick a cheap model of the llm host, named `<provider>/<model>`, for example `openrouter/qwen/qwen4-35b-a3b`. The key of the client must allow it (`models` of the client).
2. Set it in the host: `homelab.agents.rewrite.model = "<provider>/<model>";`
3. Deploy.

The wrapper reads the key file at run time. If the file is missing or the gateway fails, the prompt goes on with
the static additions only. Start a prompt with `!raw` to skip the rewrite.

## Free models as fallbacks

delegate-mcp can move to the next model when one is rate limited. Use free tiers whose terms allow API use from
your own tools (OpenRouter `:free` models, Groq, the Gemini API). Each must be a provider of the llm host, and the
client key must allow it.

1. List the free OpenRouter models that support tool calls (for `agent`):

   ```sh
   curl -s https://openrouter.ai/api/v1/models | jq -r '.data[] | select(.id | endswith(":free")) | select(.supported_parameters | index("tools")) | .id'
   ```

2. Add the models you choose to the `openrouter` key of the llm host (`providers.openrouter.keys`), and deploy it.
3. Set the order on this host, for example:

   ```nix
   homelab.agents.delegate.fallbackModels = [ "openrouter/z-ai/glm-5.3:free" ];
   ```

## Check it works

1. Run the hook by hand:

   ```sh
   echo '{"prompt":"fix the login bug"}' | enhance-prompt --format claude-hook
   ```

   The reply is JSON with the additions in it.
2. Run `claude mcp list`. `delegate` and `narsil` must be in the list and connected.
3. Run `ls ~/.claude/skills`. You see one link for each skill.
