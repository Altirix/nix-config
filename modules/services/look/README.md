# look

The pixel look of the lab's web pages: a random moving background, a random crab, and some of both that are rare. The
pictures, styles, font and script are the package `pixel-theme` in
[Altirix/nix-packages](https://github.com/Altirix/nix-packages/tree/main/pixel-theme), whose README has the list and how
to add one. This module only serves them, at `/look/` on each site of `homelab.look.sites`.

| Page | What it uses |
|---|---|
| `auth.peacocks.me` | `kanidm.css` in place of Kanidm's empty `/pkg/override.css`. The sso gateway does it (`homelab.sso.gateway.look`, [sso README](../sso/README.md)). No script: the page takes passwords. nginx adds the switch to it (`kanidm.conf`). |
| `home.peacocks.me` | `homepage.css`, and `homepage.js`: a background that reacts to the pointer and to touch, and a switch to a plain one (`homelab.home.look`, [home README](../home/README.md)). `?bg=<name>` in the address picks one. |

| Option | Default | Meaning |
|---|---|---|
| `homelab.look.sites` | `[ ]` | The sites that serve the theme. |
| `homelab.look.package` | `pixel-theme` | The theme. |

The switch at the top right picks the pixel backgrounds, or a plain dark or light page. The choice is the cookie `look` on
`peacocks.me`, kept for a year, so every page with the look can follow it.

nginx picks by the weights of the package's `theme.json`. The browser keeps a pick for 5 minutes, so it stays the same
through the steps of a sign-in. To see one of them, open `https://auth.peacocks.me/look/background/<name>.png`.
