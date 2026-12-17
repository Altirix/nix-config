# home

A start page on `hosts/edge/ionos-de` at `https://home.peacocks.me` (`homelab.home`, the `home` site in
`hosts/edge/ionos-de/services.nix`). [Homepage](https://gethomepage.dev) shows a tile for each https site of the
host. The site in front signs you in through Kanidm, and signing in at `auth.peacocks.me` lands here.

| Item | Value |
|---|---|
| Server | Homepage on `127.0.0.1:8082`, the site in front adds TLS and the sign-in |
| Tiles | every https site in `homelab.web.sites` but its own, titled by its `sso.title` (else its name), at its first domain (`tiles`) |
| Links | a tile's `links` add more pages of the same service. The tile and its links get a group of their own |
| Widgets | none. The page asks no service for anything and holds no secrets |
| Names | Homepage answers only on loopback, for `domain` (`HOMEPAGE_ALLOWED_HOSTS`) and its own loopback address |
| Settings | `config/settings.json`. `default.nix` adds the title and the tiles |
| State | none |

## Options

| Option | Default | Meaning |
|---|---|---|
| `homelab.home.enable` | `false` | Run the start page. |
| `homelab.home.domain` | none | The name of the site in front. |
| `homelab.home.title` | `"Home"` | The page's title. |
| `homelab.home.port` | `8082` | The port on loopback. |
| `homelab.home.tiles.<name>` | one per https site | `title`, `url`, `description`, `icon`, `links`, `enable`. |

Change a site's tile by its site name, or add one with a new name:

```nix
homelab.home.tiles = {
  monitoring.links.VictoriaLogs = "select/vmui/";   # a path under the tile's url, or a whole URL
  mcp.enable = false;                               # hide it
  router = { title = "Router"; url = "https://192.168.88.1/"; };
};
```

`icon` takes a Homepage icon name (`grafana.png`, `mdi-<name>`, `si-<name>`) or a URL. The browser fetches named
icons from a public CDN, so ionos-de's tiles have none.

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
