# agents

This module sets up coding agents (Claude Code) on a workstation. Today only the WSL distro uses it
(`homelab.agents.enable` in `hosts/wsl/wsl`). It uses the shared setup from Altirix/agent-config and the
`delegate-mcp` server from Altirix/nix-packages.

## What it installs

| Part | Where | Use |
| --- | --- | --- |
| `enhance-prompt` | `PATH` | Adds the shared additions to each prompt. Optional rewrite by a gateway model. |
| `delegate-mcp` | `PATH` | MCP server. Hands bulk reading to cheaper models on the gateway. |
| Claude Code hook | `/etc/claude-code/managed-settings.json` | Runs `enhance-prompt --format claude-hook` on every prompt. |
| Shared instructions | `/etc/claude-code/CLAUDE.md` | The `AGENTS.md` of agent-config. |
| Skills | `~/.claude/skills/<name>` | One link for each skill in `lib.skills` of agent-config (its `skills/` and the upstream skills it selects), to `/etc/claude-code/skills/<name>`. Made only if the name is free: a skill of your own is never replaced. New skills appear after `nix flake update agent-config`. |

The two `/etc/claude-code` paths are the system-wide "managed" paths that Claude Code documents for Linux. We did
not test them against a running Claude Code. If the hook does not run, check this first.

## Options

| Option | Default | Meaning |
| --- | --- | --- |
| `enable` | off | Turns the module on. |
| `user` | `wsl.defaultUser` | Owner of `~/.claude`. |
| `gatewayHost` | `llm` | Host that runs Bifrost. |
| `gateway` | labs address and port of `gatewayHost`, with `/v1` | Base URL of the OpenAI compatible API of the gateway. Models are named `<provider>/<model>`. |
| `anthropicBaseUrl` | the same, with `/anthropic` | Read only. Value of `ANTHROPIC_BASE_URL` for Claude Code. The module sets no environment: the key is a secret, you set `ANTHROPIC_AUTH_TOKEN` yourself |
| `keyFile` | `~/.config/agents/bifrost-key` | This client's gateway key (`bifrost-key-workstation`). A plain file, mode 600. |
| `delegate.defaultModel` | `null` | Model for `delegate-mcp` when the agent names none. |
| `delegate.privateModels` | `[ ]` | Models that stay in the lab. `private` calls use only these. |
| `rewrite.model` | `null` | Gateway model that rewrites prompts. `null`: no rewrite. |

## Set up

1. Get the gateway key of this client, `bifrost-key-workstation`. The owner of the llm host makes it
   ([../../services/bifrost/README.md](../../services/bifrost/README.md#add-a-client), client name `workstation`) and
   gives it to you. The source address of the workstation must be in `allowedClients` of the llm host too.
2. Write the key to the key file. The WSL distro has no sops key, so you do this by hand:

   ```sh
   mkdir -p ~/.config/agents
   read -rs KEY && printf '%s' "$KEY" | install -m 600 /dev/stdin ~/.config/agents/bifrost-key
   ```

3. Deploy the host (`homelab-deploy`, see the top-level README).
4. Add the MCP server once. The module does not do this:

   ```sh
   claude mcp add --scope user delegate -- delegate-mcp
   ```

## Turn on prompt rewriting

1. Pick a cheap model of the llm host, named `<provider>/<model>`, for example `openrouter/deepseek/deepseek-chat`. The key of the client must allow it (`models` of the client).
2. Set it in the host: `homelab.agents.rewrite.model = "<provider>/<model>";`
3. Deploy.

The wrapper reads the key file at run time. If the file is missing or the gateway fails, the prompt goes on with
the static additions only. Start a prompt with `!raw` to skip the rewrite.

## Check it works

1. Run the hook by hand:

   ```sh
   echo '{"prompt":"fix the login bug"}' | enhance-prompt --format claude-hook
   ```

   The reply is JSON with the additions in it.
2. Run `claude mcp list`. `delegate` must be in the list and connected.
3. Run `ls ~/.claude/skills`. You see one link for each skill.
