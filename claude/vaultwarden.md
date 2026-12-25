# Vaultwarden: handoff

Read `modules/services/vaultwarden/README.md` first. Last update: 2026-12-25.

| Item | State |
|---|---|
| VM `vault` | Written, not installed. No secrets, so no `.sops.yaml` rule until its backups are on |
| Test | `vaultwarden`, 5 minutes without KVM ([cloud-session.md](cloud-session.md)). Its API calls also run against the package's binary alone, in seconds, which is quicker when an update breaks them |
| Not tested | A real Bitwarden app, the web vault in a browser, and a real device through the tunnel to the edge's public address: the test's `allow` list has a plain address |
| Why `allow` has only the devices | The router masquerades into the tunnel, so at the edge every lab VM and every home device has the router's address. Allowing that address lets the lab's untrusted VMs in |
| Off-site backups | Off, as on each host. Then `hosts/virtual/vault/secrets.yaml` and a router rule for the shared zone (backup README) |
