# open-webui

Open WebUI on `hosts/virtual/llm` (`10.100.2.15`), next to Bifrost. It is the chat for people, at
`https://chat.peacocks.me` behind Kanidm sign-in (the `chat` site in `hosts/edge/ionos-de/services.nix`, members of
`web_users`). Bifrost (`modules/services/bifrost`, port 4000 on the same host) is its only model backend. It has its own virtual
key, `bifrost-key-open-webui`, like every client of the gateway. Models are named `<provider>/<model>`.

## Sign-in

There is no second login. The edge names the signed-in user in `X-Forwarded-User`. Open WebUI trusts it (trusted
header auth) and makes the user on the first request.

| Fact | Value |
| --- | --- |
| Who can reach port 80 | Only the edge (`trustedProxies`). Nginx refuses all others. |
| Name header | `X-Forwarded-User` (the Kanidm name) |
| Email header | `X-Forwarded-Email`, made by nginx as `<user>@<emailDomain>`. No user header: no email, and Open WebUI answers 400 |
| Why nginx makes the email | The edge sends no email. Open WebUI needs one. |
| Login and sign-up forms | Off |
| Role of a new user | `defaultUserRole`, `user` by default |
| Gateway key | Secret `apiKeySecret` (default `open-webui-bifrost-key`, the llm host sets `bifrost-key-open-webui`). Base URL `openaiBaseUrl`, `http://127.0.0.1:4000/v1` |
| Replies | nginx does not buffer them and waits up to 1 hour (`config/proxy.conf`) |
| Telemetry | Off |
| Ollama | Off, unless `ollamaBaseUrl` is set |

The first user to sign in is admin. Open WebUI does this itself.

Settings in `default.nix` win on every start (`ENABLE_PERSISTENT_CONFIG=False`). A change in the admin panel for
one of those settings is lost at the next restart. Change it in Nix.

## Router (MikroTik)

`labs: edge to llm` (80) on the router (Altirix/Mikrotik).

## Set up

1. Point an A record for `chat.peacocks.me` at the VPS. Add the router rule.
2. Give the sign-in client a secret. Uncomment the `chat` site in `hosts/edge/ionos-de/services.nix`. Then deploy `auth` (it makes the client, `ionos-de-chat`) and `ionos-de`:

   ```sh
   openssl rand -base64 32 | tr -- '+/' '-_'
   sops secrets/sso.yaml   # ionos-de-chat: <it>
   ```

3. Make the gateway key for Open WebUI. Put it in `hosts/virtual/llm/secrets.yaml`, then deploy `llm`. The host names
   it with `apiKeySecret`, and `open-webui` is in `homelab.bifrost.clients`:

   ```sh
   echo "sk-bf-$(openssl rand -hex 32)"
   sops hosts/virtual/llm/secrets.yaml   # bifrost-key-open-webui: <the key>
   ```

4. Open `https://chat.peacocks.me` and sign in. You are admin if you are the first.

## Chats and connections are per user

| Item | Who sees it |
|---|---|
| Chats | Only the user who made them. Admins cannot open or export them |
| Workspace items (models, prompts, knowledge) marked private | Only their owner |
| The shared connection (Bifrost, `bifrost-key-open-webui`) | Every signed-in user |
| A user's own connection (Settings, Connections) | Only that user. The key is kept in their settings |

A user's own connection is called from their browser, not from this host.
The endpoint must be reachable from that browser and allow its origin (CORS).
Use it for a paid key that only you may use, for example your own API key.

The admin can still read the database on the host, so this is not encryption.

## Make someone admin

The first user to sign in is admin. That admin changes roles in the admin panel, under Users.

## Backups

State is in `/var/lib/private/open-webui`: the SQLite database (`data/webui.db`, dumped before each backup), uploads and
the vector store. The model and embedding caches are not backed up. They download again.
