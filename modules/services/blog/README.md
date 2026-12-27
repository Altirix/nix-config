# blog

The personal site, [Altirix/web](https://github.com/Altirix/web): projects and posts, on `hosts/edge/ionos-de`
(`homelab.blog`, the `blog-staging` site in `hosts/edge/ionos-de/services.nix`). For now it is a dummy with three
placeholder projects and one article, at `http://10.0.0.1`, only reachable through the tunnel.

New content needs no deploy:

| Step | Where | When |
|---|---|---|
| Push a post to the default branch | Altirix/web | |
| Build and check the site, put the files on the branch `built` | GitHub Actions in Altirix/web (`publish.yml`) | on each push |
| Take the new files and switch to them | `blog-sync.timer` on the edge | every minute |

| Item | Value |
|---|---|
| Server | Caddy on `127.0.0.1:8086`, without an admin port, a `homelab.web` site in front |
| Files | `/var/lib/blog/current`, a link to the served build. The one before it stays in `releases/` |
| Settings | `config/Caddyfile` and the security headers of Altirix/web, as `flake.lock` pins them (the input `web`) |
| Secrets | none, the repository is public |
| Backup | none, the files come back from GitHub |

Who can push to Altirix/web can change the pages, but not the server's settings: those move only with `flake.lock`.
When GitHub is away, or a build has no `index.html`, the site stays as it is and `blog-sync.service` fails until the
next run that works.

## Options

| Option | Default | Meaning |
|---|---|---|
| `homelab.blog.enable` | `false` | Serve the site. |
| `homelab.blog.repository` | none | Git URL of the built site, readable without signing in. |
| `homelab.blog.branch` | `"built"` | The branch with the built files. |
| `homelab.blog.interval` | `"1min"` | How often to look for a new build. |
| `homelab.blog.port` | `8086` | The port on loopback. |

## Commands

On ionos-de, take a new build now, and see what is served:

```sh
sudo systemctl start blog-sync
```

```sh
journalctl -u blog-sync -n 20; readlink /var/lib/blog/current
```

After a change to `config/` in Altirix/web, move the pin and deploy ionos-de:

```sh
nix flake update web
```

## Make it public

1. Point the name's A record at ionos-de.
2. In `hosts/edge/ionos-de/services.nix`, give the `blog` site the name, `https = true` and the `upstream` of
   `blog-staging`, in place of its `root`.
3. In Altirix/web, set `url` in `src/config/site.ts` to the same name.
4. Deploy ionos-de. ACME gets the certificate.

The site sends `Strict-Transport-Security` with `includeSubDomains`. The edge replaces it with its own, a day and for that
name only ([web/README.md](../web/README.md), Notes).
