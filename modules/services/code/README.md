# code

T3 Code and the coding agents on `hosts/virtual/dev` (`10.100.1.14`, agents zone). T3 Code is a web UI for coding
agents. It starts Claude Code, Codex and Antigravity (`agy`) on this host, one thread each, and shows their output,
diffs and a terminal. Many threads can run at the same time, each in its own git worktree.

Use it from:

| Where | Address | Sign-in |
| --- | --- | --- |
| A browser, anywhere | `https://code.peacocks.me` (the `code` site in `hosts/edge/ionos-de/services.nix`) | Kanidm (members of `web_users`), then T3 Code pairing |
| The T3 Code app on the PC, at home | `http://dev.labs.internal` | T3 Code pairing |

The agents delegate work to Bifrost on llm (`modules/system/agents`, delegate-mcp) with this host's gateway key,
`bifrost-key-dev`.

## How it runs

| Fact | Value |
| --- | --- |
| User | `code` (`homelab.code.user`). No sudo: the agents run its shell commands |
| Service | `t3code.service`, `t3 serve` on `127.0.0.1:3773` |
| Way in | nginx on port 80. It passes the client's `Host` on, because T3 Code checks the websocket against it (`config/proxy.conf`) |
| State | `/home/code/.t3` (threads, projects, paired devices). The agents' sign-ins are in `/home/code/.claude`, `.codex` and so on |
| Agents | `homelab.code.agents`: `claude-code`, `codex`, `antigravity-cli` |
| Other tools | `homelab.code.extraPackages`: git, gh, nix, Node.js, ripgrep, fd, jq, make |
| Telemetry | Off (`T3CODE_TELEMETRY_ENABLED=false`, `DO_NOT_TRACK=1`) |

T3 Code asks every new browser or app for a pairing token, also behind the Kanidm sign-in. A token works one time.

## Router (MikroTik)

| Rule | Why |
| --- | --- |
| `labs: edge to dev` (80) | The site. `homelab-router apply` makes it |
| `labs: dev to llm` (4000) | delegate-mcp to Bifrost. Add it by hand (Altirix/Mikrotik), see `modules/services/bifrost/README.md` |
| home to the agents zone on http (80) | The app at home. The zone policy has it already |

The agents also need the internet (their providers, git remotes, package registries). The agents zone goes out like
the other zones.

## Set up

1. Point an A record for `code.peacocks.me` at the VPS. Install the VM
   ([hosts/README.md](../../../hosts/README.md#add-a-vm)), then run `homelab-router apply`.
2. Give the sign-in client a secret, then deploy `auth` (it makes the client, `ionos-de-code`) and `ionos-de`:

   ```sh
   openssl rand -base64 32 | tr -- '+/' '-_'
   sops secrets/sso.yaml   # ionos-de-code: <it>
   ```

3. Make the gateway key for dev. Put it in `hosts/virtual/llm/secrets.yaml` before you deploy `llm` (the deploy
   fails without it), then deploy `llm`:

   ```sh
   echo "sk-bf-$(openssl rand -hex 32)"
   sops hosts/virtual/llm/secrets.yaml   # bifrost-key-dev: <the key>
   ```

   Put the same key on dev, for delegate-mcp (`modules/system/agents/README.md`):

   ```sh
   sudo -u code install -D -m 600 /dev/stdin /home/code/.config/agents/bifrost-key
   ```

4. Sign in the agents one time, as `code`, on dev:

   ```sh
   sudo -u code -i claude auth login
   sudo -u code -i codex login --device-auth
   sudo -u code -i agy
   ```

5. Pair a browser or the app. Make a token on dev, then open the site and paste it:

   ```sh
   sudo -u code t3 auth pairing create --base-dir /home/code/.t3
   ```

6. Clone the repositories into `/home/code` (as `code`, with `gh auth login` first). Add them in T3 Code as projects.

## Devices

List the paired devices, then revoke one by its id:

```sh
sudo -u code t3 auth session list --base-dir /home/code/.t3
sudo -u code t3 auth session revoke <id> --base-dir /home/code/.t3
```

## Backups

`/home/code/.t3/userdata`, with its two SQLite databases dumped first. The agents' sign-ins are not backed up, do
step 4 again. The clones are on their remotes.

## Tests

`tests/code.nix`: T3 Code refuses a browser that has not paired, pairs with a token, and serves its websocket through
the front door and on port 80. The agent CLIs are on the PATH of the `code` user, which has no sudo.
