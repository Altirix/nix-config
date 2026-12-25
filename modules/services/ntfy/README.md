# ntfy

An [ntfy](https://ntfy.sh) push server on `hosts/edge/ionos-de` at `https://ntfy.peacocks.me` (`homelab.ntfy`, the
`ntfy` site in `hosts/edge/ionos-de/services.nix`). The monitoring VM's Alertmanager sends each alert to the topic
`alerts`, and the ntfy app on the phone shows it.

| Item | Value |
|---|---|
| Server | ntfy on `127.0.0.1:2586`, the site in front adds TLS |
| Accounts | `homelab.ntfy.users`: `phone` reads `alerts`, `alertmanager` publishes to `alerts` and `heartbeat` |
| Anyone else | Nothing: no account, no access (`auth-default-access: deny-all`). No sign-up. |
| Secrets | `ntfy-hash-<user>` in `hosts/edge/ionos-de/secrets.yaml`, the bcrypt hash of each password |
| Also on the site | `/vulnerability-data/`, public data for the monitoring VM's weekly scan ([vulnerabilities README](../vulnerabilities/README.md)) |
| Metrics | `127.0.0.1:9095`, vmagent scrapes it (job `ntfy`) |

ntfy keeps messages for 12 hours, so a phone that was offline gets what it missed when it connects again.

## Options

| Option | Default | Meaning |
|---|---|---|
| `homelab.ntfy.enable` | `false` | Run ntfy. |
| `homelab.ntfy.domain` | none | The name of the site in front. |
| `homelab.ntfy.port` | `2586` | The port on loopback. |
| `homelab.ntfy.metricsPort` | `9095` | The metrics port on loopback. |
| `homelab.ntfy.users` | `{ }` | Account to topic to `ro`, `wo` or `rw`. |
| `homelab.ntfy.upstream` | `null` | Set `"https://ntfy.sh"` for iPhones (below). |
| `homelab.ntfy.watchdog.enable` | `false` | Tell `alerts` when the heartbeat stops ([Watchdog](#watchdog)). |
| `homelab.ntfy.watchdog.silence` | `"15m"` | How long without a heartbeat before it tells. |

An account that you remove from `users` is deleted at the next start of ntfy.

## How alerts get here

The monitoring VM has no DNS and no way to the internet. It has one way out: the router rule
`labs: monitoring to ntfy`, from `10.100.0.11` to the edge's tunnel address `10.0.0.1`, TCP `443`.
`hosts/virtual/monitoring/default.nix` maps `ntfy.peacocks.me` to `10.0.0.1`, so the certificate check passes.
Alertmanager signs in as `alertmanager` with `ntfy-password` from `hosts/virtual/monitoring/secrets.yaml`
([monitoring README](../monitoring/README.md#alerts)).

## Watchdog

If the monitoring VM, its network or Alertmanager stops, no alert can say so. So the check runs the other way:

| Step | What |
|---|---|
| 1 | vmalert's `Watchdog` rule always fires. Alertmanager sends it to the topic `heartbeat` every 5 minutes. |
| 2 | On the edge, `ntfy-watchdog.timer` runs every 5 minutes. It asks ntfy for `heartbeat` messages of the last `watchdog.silence`. |
| 3 | None: it sends "Monitoring is silent" to `alerts`, high priority, again every 6 hours while it stays silent. |
| 4 | When heartbeats come back: "Monitoring is back". |

The check signs in as the account `watchdog` (reads `heartbeat`, publishes to `alerts`). Its token is made on the
edge at first start (`ntfy-watchdog-token.service`, `/var/lib/ntfy-watchdog-token`), so it needs no secret. The
phone doesn't subscribe to `heartbeat`.

## Set up

1. Point `ntfy.peacocks.me`'s A record at ionos-de.
2. Choose the phone's password and make its hash. Anywhere with nix:

   ```sh
   nix shell nixpkgs#apacheHttpd -c htpasswd -nBC 10 phone
   ```

   It asks for the password twice. The hash is the part after `phone:`.
3. Add both hashes to the edge's secrets. `ntfy-hash-alertmanager` is the hash of `ntfy-password` in
   `hosts/virtual/monitoring/secrets.yaml`:

   ```sh
   sops hosts/edge/ionos-de/secrets.yaml
   ```

   ```yaml
   ntfy-hash-phone: <hash of the phone's password>
   ntfy-hash-alertmanager: <hash of ntfy-password>
   ```

4. Add the router rule `labs: monitoring to ntfy` (Altirix/Mikrotik).
5. Deploy ionos-de, then monitoring.
6. In the ntfy app: add the server `https://ntfy.peacocks.me` with the user `phone` and its password (Settings,
   Manage users). Then subscribe to the topic `alerts` on that server.

To send a test alert, on monitoring:

```sh
curl -H 'Content-Type: application/json' http://127.0.0.1:9093/api/v2/alerts -d '[{"labels": {"alertname": "Test", "instance": "monitoring"}}]'
```

It comes after about 30 seconds.

## iPhone

An iPhone gets no push from a self-hosted server alone. Set `homelab.ntfy.upstream = "https://ntfy.sh";` and ntfy.sh
wakes the app, which then gets the message from this server. ntfy.sh gets a hash of the topic and the message ID,
not the message. On Android, leave it `null`: the app keeps its own connection open.
