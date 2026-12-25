# home

A start page on `hosts/edge/ionos-de` at `https://home.peacocks.me` (`homelab.home`, the `home` site in
`hosts/edge/ionos-de/services.nix`). [Homepage](https://gethomepage.dev) shows how the lab is doing and a tile for each
https site of the host. The site in front signs you in through Kanidm, and signing in at `auth.peacocks.me` lands here.

| Item | Value |
|---|---|
| Server | Homepage on `127.0.0.1:8082`, the site in front adds TLS and the sign-in |
| Lab | with `metricsFrom`, cards read from the collector ([Cards](#cards)) |
| Tiles | every https site in `homelab.web.sites` but its own, titled by its `sso.title` (else its name), at its first domain (`tiles`) |
| Links | a tile's `links` add more pages of the same service. The tile and its links get a group of their own |
| Dots | each tile's `check`, asked from the host: the site as a visitor gets it, or the service itself when a sign-in or an `allow` list is in front. Green up to status 403, red above it or without an answer |
| Icons | `/icons/<name>`, the ones in `config/icons.json` (pinned, from dashboard-icons and Material Design Icons), served by the host |
| Secrets | none. The collector's query port only reads and asks for no credentials |
| Names | Homepage answers only on loopback, for `domain` (`HOMEPAGE_ALLOWED_HOSTS`) and its own loopback address |
| Settings | `config/settings.json`, `config/custom.css`. `default.nix` adds the title, the cards and the tiles |
| Look | with `look`, the lab's pixel look ([look README](../look/README.md)): `/look/homepage.css` over Homepage's own style, `/look/homepage.js` for the moving background and the switch to a plain dark or light one. The choice is the cookie `look`, which the sign-in page reads too |
| State | none |

## Cards

The host asks the collector's query port ([monitoring README](../monitoring/README.md#ports)), the browser only the
host. On ionos-de that is the router rule that Grafana's site has already. Anyone who may open the page (`web_users`)
sees the cards, also without access to Grafana (`monitoring_users`).

| Card | Shows | Source |
|---|---|---|
| Right now | hosts that report, hosts silent for up to a day, sites that fail their check, failed units | VictoriaMetrics |
| Alerts | what fires, without what is silenced | Alertmanager |
| a card per host in `machines` | CPU, memory, Incus instances, uptime | VictoriaMetrics |
| Ceph | raw space used and free, OSDs down, placement groups that aren't clean | VictoriaMetrics |
| Fullest disks | the fullest filesystem of each host, the top 5 | VictoriaMetrics |
| Oldest backups | hours since the last offsite backup, the 5 oldest | VictoriaMetrics |

A `-` or "No items found" means that no data comes in, never that all is well. Each card leads to its Grafana dashboard.
The queries are in `cards.nix`.

## Options

| Option | Default | Meaning |
|---|---|---|
| `homelab.home.enable` | `false` | Run the start page. |
| `homelab.home.domain` | none | The name of the site in front. |
| `homelab.home.title` | `"Home"` | The page's title. |
| `homelab.home.port` | `8082` | The port on loopback. |
| `homelab.home.look` | `false` | The lab's pixel look. Without it, Homepage's own. |
| `homelab.home.metricsFrom` | none | The host that runs the collector. Without it the page has only tiles. |
| `homelab.home.metricsUrl` | its query port | Where the cards read. |
| `homelab.home.dashboardsUrl` | its Grafana site | Where the cards lead. |
| `homelab.home.machines` | none | Hosts with a card of their own. |
| `homelab.home.tiles.<name>` | one per https site | `title`, `url`, `description`, `icon`, `group`, `check`, `links`, `enable`. |

Change a site's tile by its site name, or add one with a new name:

```nix
homelab.home.tiles = {
  monitoring.links.VictoriaLogs = "select/vmui/";   # a path under the tile's url, or a whole URL
  mcp.enable = false;                               # hide it
  router = { title = "Router"; url = "https://192.168.88.1/"; };
};
```

`icon` takes `/icons/<name>`, or a Homepage icon name (`grafana.png`, `mdi-<name>`, `si-<name>`) or a URL. The browser
fetches named icons from a public CDN, so ionos-de uses only its own. To add one, put its URL and hash in
`config/icons.json` (`nix store prefetch-file <url>`).

## Landing after sign-in

Kanidm sends a browser to its own list of apps (`/ui/apps`) after it signs in. The sso gateway
(`homelab.sso.gateway.landing`, [sso README](../sso/README.md)) sends it to this page instead. Its default is this
page when the host has one.

## Set up

1. Point `home.peacocks.me`'s A record at ionos-de.
2. Add the site's client secret, keyed `ionos-de-home`, to `secrets/sso.yaml`:

   ```sh
   openssl rand -base64 32 | tr -- '+/' '-_'
   ```

   ```sh
   sops secrets/sso.yaml
   ```

3. Deploy `auth` (the new client), then ionos-de. ACME gets the certificate.
