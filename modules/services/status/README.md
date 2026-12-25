# status

A public status page on `hosts/edge/ionos-de` at `https://status.peacocks.me` (`homelab.status`, the `status`
site in `hosts/edge/ionos-de/services.nix`). [Gatus](https://gatus.io) checks each site every minute from the edge,
the way a visitor does: public DNS, TLS, the tunnel home. Anyone can read the page. There is no sign-in and no admin.

| Item | Value |
|---|---|
| Server | Gatus on `127.0.0.1:8085`, the site in front adds TLS |
| Sites shown | every https site in `homelab.web.sites` but its own and those with an `allow` list, by the site's name (`targets`) |
| A site is up when | it answers in 10 s with 2xx, a redirect (not followed), 401, 403 or 404 (`config/endpoint.yml`), as the monitoring VM's site checks |
| History | `/var/lib/gatus/data.db`, for the uptime bars. Lost, the page starts again empty |
| Alerts | none. The monitoring VM's `SiteDown` tells the phone ([monitoring README](../monitoring/README.md#alerts)) |
| Settings | `config/gatus.yml`, `config/endpoint.yml`. `default.nix` adds the address, the title and the sites |

## Options

| Option | Default | Meaning |
|---|---|---|
| `homelab.status.enable` | `false` | Run the status page. |
| `homelab.status.domain` | none | The name of the site in front. |
| `homelab.status.title` | `"Status"` | The page's title. |
| `homelab.status.port` | `8085` | The port on loopback. |
| `homelab.status.targets` | each https site without an `allow` list | Name to URL. Set it to show fewer sites. |

Everyone can read each name and whether it is up. To leave a site out, set `targets` yourself:

```nix
homelab.status.targets = {
  ntfy = "https://ntfy.peacocks.me/";
  docs = "https://docs.peacocks.me/";
};
```

## When the edge is down

Gatus runs on the edge, so if ionos-de stops, the page stops too, and ntfy can't tell the phone. A check from
outside covers that: for example a free UptimeRobot monitor on `https://status.peacocks.me/`, with alerts by email
or its app.

## Set up

1. Point `status.peacocks.me`'s A record at ionos-de.
2. Deploy ionos-de. ACME gets the certificate, the page shows each site after its first check.
