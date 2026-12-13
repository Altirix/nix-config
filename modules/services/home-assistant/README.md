# home-assistant

Home Assistant on `hosts/virtual/hass` (`10.100.2.13`, apps zone), at `https://ha.peacocks.me` behind Kanidm sign-in
(the `hass` site in `hosts/edge/ionos-de/services.nix`, members of `web_users`), then Home Assistant's own login.
The sign-in in front only takes a browser session, so from outside nothing using Home Assistant's own tokens gets
through: no companion apps, long-lived access tokens or webhooks (`/api/...`), only browsers.

## Router (MikroTik)

Only the edge gets in, to port 8123: `nix-config: labs: edge to hass` on the router. `homelab-router apply` makes the rule
([modules/networking/router/README.md](../../networking/router/README.md)). From home use the site too.

## Set up

1. Point an A record for `ha.peacocks.me` at the VPS. Install the VM
   ([hosts/README.md](../../../hosts/README.md#add-a-vm)), run `homelab-router apply` (the router rule and the VM's name).
2. Give its sign-in client a secret, then deploy `auth` (it makes the client, `ionos-de-hass`) and `ionos-de`:

   ```sh
   openssl rand -base64 32 | tr -- '+/' '-_'
   sops secrets/sso.yaml   # ionos-de-hass: <it>
   ```

3. Open the site, create the owner account (the first to get there takes it).

## Octopus Energy tariff comparison

The integration (BottlecapDave's, `customComponents`) reads the smart meter's half-hourly consumption from
Octopus's API (api.oegb-kraken.energy, api.backend.octopus.energy), out through the tunnel like the rest of labs.

1. Settings, Devices & services, Add integration, Octopus Energy, Account: the API key and account number from
   octopus.energy/dashboard/new/accounts/personal-details/api-access.
2. Add integration, Octopus Energy again, Tariff Comparison, once per tariff to compare: the meter, the product
   code (`code` in api.oegb-kraken.energy/v1/products/, e.g. Agile's `AGILE-24-10-01`) and the tariff code for
   your region (`code` under the product's URL, e.g. `E-1R-AGILE-24-10-01-A`, the letter at the end of your current
   tariff's). Each gives a `..._previous_accumulative_cost_<name>` sensor, the same consumption priced on that tariff.
3. Put those and the current tariff's `..._previous_accumulative_cost` on a dashboard (statistics graph, daily).

Readings arrive a day or so late, so the comparison is for yesterday and before, never today.
