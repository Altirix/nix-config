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
| Skills | `~/.claude/skills/<name>` | One link for each folder in `skills/` of agent-config. New skills appear after `nix flake update agent-config`. |

The two `/etc/claude-code` paths are the system-wide "managed" paths that Claude Code documents for Linux. We did
not test them against a running Claude Code. If the hook does not run, check this first.

## Options

| Option | Default | Meaning |
| --- | --- | --- |
| `enable` | off | Turns the module on. |
| `user` | `wsl.defaultUser` | Owner of `~/.claude`. |
| `gatewayHost` | `llm` | Host that runs LiteLLM. |
| `gateway` | labs address and port of `gatewayHost`, with `/v1` | Base URL of the gateway. |
| `keyFile` | `~/.config/agents/litellm-key` | This client's LiteLLM key. A plain file, mode 600. |
| `delegate.defaultModel` | `null` | Model for `delegate-mcp` when the agent names none. |
| `delegate.privateModels` | `[ ]` | Models that stay in the lab. `private` calls use only these. |
| `rewrite.model` | `null` | Gateway model that rewrites prompts. `null`: no rewrite. |

## Set up

1. Make a virtual key for this client. Follow "Virtual keys" in
   [../../services/litellm/README.md](../../services/litellm/README.md#virtual-keys). Use an alias such as
   `workstation`.
2. Write the key to the key file. The WSL distro has no sops key, so you do this by hand:

   ```sh
   mkdir -p ~/.config/agents
   read -rs KEY && printf '%s' "$KEY" | install -m 600 /dev/stdin ~/.config/agents/litellm-key
   ```

3. Deploy the host (`homelab-deploy`, see the top-level README).
4. Add the MCP server once. The module does not do this:

   ```sh
   claude mcp add --scope user delegate -- delegate-mcp
   ```

## Turn on prompt rewriting

1. Pick a cheap model from `models` of the llm host. The virtual key must be allowed to use it.
2. Set it in the host: `homelab.agents.rewrite.model = "<model_name>";`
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
