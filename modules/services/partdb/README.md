# partdb

Part-DB on `hosts/virtual/partdb` (`10.100.2.10`, apps zone), at `https://parts.peacocks.me` behind Kanidm sign-in
(the `partdb` site in `hosts/edge/ionos-de/services.nix`, members of `web_users`), then Part-DB's own login.

## Router (MikroTik)

Only the edge gets in, `nix-config: labs: edge to partdb` on the router. `homelab-router apply` makes the rule
([modules/networking/router/README.md](../../networking/router/README.md)). From home use the site too.

## Logged in only

Logged out, Part-DB acts as its built-in `anonymous` user, which a fresh install lets read everything. Disabling that
user changes nothing in 2.4, and its permissions live in Part-DB's database, so taking them away is a one-time step
in its UI: as an admin, open the users admin, edit `anonymous`, take it out of every group and set every permission
to Forbid. Check from a private window that the site only offers the login.
