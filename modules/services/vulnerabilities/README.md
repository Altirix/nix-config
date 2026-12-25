# vulnerabilities

Every Monday at 18:00 the monitoring VM compares what each host runs with the public lists of known vulnerabilities. The
phone gets a message when something is urgent. A quiet Monday means nothing urgent was found: a scan that fails is a
`SystemdUnitFailed` alert.

| Part | File | Where | What it does |
|---|---|---|---|
| Package list | `default.nix`, `scripts/inventory.sh` | every host that sends its journal | Once a day, the names and versions of all packages of the running system and the booted kernel go to the journal, and with it to the monitoring VM. Also which CVEs nixpkgs patches in them (`scripts/patched.py`). |
| Public data | `feeds.nix`, `scripts/feeds.sh` | ionos-de | Every Monday at 05:00, a download of about 150 MB: the NVD's CVEs of the last 6 years, CISA's list of exploited ones, the EPSS scores, the kernel's own CVE records. The edge serves them at `ntfy.peacocks.me/vulnerability-data/`, only to what comes from the router's end of the tunnel. |
| Scan | `scan.nix`, `scan/` | monitoring | Matches the two, prints every finding to its journal and sends the urgent ones to the topic `alerts`. |

The monitoring VM can't reach the internet, and doesn't here: it gets the data on the one way out it has, the router rule
`labs: monitoring to ntfy`. No host learns what another one runs, and nothing about the lab leaves it.

## What is urgent

| Finding | Phone |
|---|---|
| Attackers use it (on CISA's list) | yes |
| EPSS is 10% or more: the likelihood that attackers use it within 30 days (`scan.epss`) | yes |
| Everything else, whatever its CVSS score | no, only in the log |
| A host that sends logs but no package list, or data older than 10 days | yes, at normal priority when nothing is urgent |

A message names each package once, with its hosts, and says `New.` when last week's didn't have it. It comes again each
Monday until the package is updated: merge the flake.lock update that opens on Monday mornings, then deploy.

Tap the message for every finding, or search VictoriaLogs:

```
SYSLOG_IDENTIFIER:="vulnerability-scan"
```

## What it can't see

| Not found | Why |
|---|---|
| A library inside another program, such as Go modules, Rust crates, npm packages, or a copy in the source | the store only names packages |
| A package whose name differs from its name in the CVE list | add it to `scan/products.json` |
| A CVE that the NVD has not matched to a product yet. It only does that for some | those that attackers use come first there |
| Container images, Windows VMs, the router, wsl, the honeypot | they send no package list |

## False alarms

A package is matched by its name and version. A CVE is left out when it is for other software of that name (a Jenkins
plugin called git), needs another operating system, is patched in nixpkgs under its CVE number, or is
fixed in the kernel branch that the host runs.

For one that still comes through, in `hosts/virtual/monitoring/default.nix`:

```nix
homelab.vulnerabilities.scan.ignore.CVE-2022-36883 = "Jenkins' git plugin, not git";
```

This repo is public. Only list false alarms there, never a vulnerability that a host really has.

## Set up

1. The router rule `labs: monitoring to ntfy` has to be there, as for every alert ([ntfy README](../ntfy/README.md)).
2. Deploy ionos-de and monitoring, then the other hosts. Until a host is deployed, the message names it as not checked.
3. To see a first result without waiting for Monday, run the three parts in this order.

   On ionos-de:

   ```sh
   sudo systemctl start vulnerability-data
   ```

   On each host:

   ```sh
   sudo systemctl start package-inventory
   ```

   On monitoring, a minute later:

   ```sh
   sudo systemctl start vulnerability-scan
   journalctl -u vulnerability-scan -n 30
   ```
