# Vaultwarden: handoff

Read `modules/services/vaultwarden/README.md` first. Last update: 2026-12-26.

| Item | State |
|---|---|
| VM `vault` | Written, not installed. No secrets, so no `.sops.yaml` rule until its backups are on |
| Test | `vaultwarden`, 5 minutes without KVM ([cloud-session.md](cloud-session.md)). Its API calls also run against the package's binary alone, in seconds, which is quicker when an update breaks them |
| Not tested | A real Bitwarden app, and the web vault in a browser |
| Access | The owner chose "Public, like Bitwarden" on 2026-12-26, over a list of tunnel devices |
| Off-site backups | Off, as on each host. Then `hosts/virtual/vault/secrets.yaml` and a router rule for the shared zone (backup README) |
