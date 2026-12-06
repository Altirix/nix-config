# balance

[Balance](https://github.com/Altirix/balance), bill splitting without accounts, on `hosts/virtual/balance`
(`10.100.2.14`, apps zone), at `https://balance.peacocks.me` through the edge (the `balance` site in
`hosts/edge/ionos-de/services.nix`). Its packages and its NixOS module, `services.balance`, come from
[Altirix/nix-packages](https://github.com/Altirix/nix-packages) (`balance/README.md` there has every option);
`homelab.balance` sets it up for this lab.

On the VM: the API and the worker (Node), PostgreSQL, receipt photos in `/var/lib/balance/files`, and Caddy.

## Who gets in

There is no Kanidm sign-in in front, unlike the other apps: Balance has no accounts. A group opens with its join
link, which carries the group's token, and a PIN if the group sets one. So housemates and friends use it without an
account anywhere.

The site is on the internet, so only the operator makes groups (`homelab.balance.groupCreation = "operator"`, the
default here): a stranger finds an app that can create nothing. Members of a group can still do everything in it.
`"open"` lets anyone who reaches the site make groups, within Balance's own rate limits and quotas.

## How it's served

```
browser --https--> edge nginx --http, labs--> Caddy :80 --> API 127.0.0.1:8787
                   (name, certificate)        (web app, headers, /v1)
```

The edge holds the name and the certificate. Caddy on the VM is only the file server behind it: the web app with the
CSP, cache rules and body limits of Balance's own Caddyfile, and `/v1` to the API. It serves plain HTTP and asks for
no certificate.

The API limits each client by its address. The edge puts the client's address in `X-Forwarded-For`, Caddy keeps that
header only from the edge (`homelab.balance.trustedProxies`) and adds the edge's address, and the API reads the
second entry from the right (`trustedProxyHops = 2`). Anyone else's header is replaced, so nobody picks their own
address. `tests/balance.nix` runs this chain: two clients, one shut out for failed sign-ins, the other not.

## Router (MikroTik)

`labs: edge to balance` (80) on the router (Altirix/Mikrotik). Once a day the worker fetches exchange rates from
`api.frankfurter.dev` over https, which the apps zone reaches like the rest of the internet.

## Set up

1. Point an A record for `balance.peacocks.me` at the VPS. Deploy the hypervisors, install the VM
   ([hosts/README.md](../../../hosts/README.md#add-a-vm)), add the router rule (Altirix/Mikrotik).
2. Deploy `ionos-de`, ACME gets the certificate.
3. Make a group. The first `--member` is its creator, the link is printed once:

   ```sh
   ssh admin@balance.labs.internal sudo balance-admin groups create --name "Flat 3" --currency GBP --member Ana --member Ben
   ```

   Open the link on your own device and send it to the others: each picks who they are. `balance-admin groups list`
   and `balance-admin stats` show what the server holds, never what's in a group.

## Receipt scan

Off on the server. The app reads receipts on the device itself, nothing is sent anywhere for that. A scan on the
server is `services.balance.scan` (nix-packages' `balance/README.md`): a vision model on a GPU of the lab through
Ollama, or the hosted Claude API, where the photos leave the lab and its key goes in the host's `secrets.yaml`.

## Backups

The database `balance` and the receipt photos in `/var/lib/balance/files`
([backup/README.md](../backup/README.md)), off until the host turns them on.

## Updates

A new Balance commit lands in nix-packages first, the weekly lock update brings it here. The migrations run before
the API starts and only go forward: a rollback, the deploy tool's own included, runs the older code on the newer
schema. Before an update with new migrations, keep a dump:

```sh
ssh admin@balance.labs.internal 'sudo -u postgres pg_dump -C balance > balance.sql'
```
