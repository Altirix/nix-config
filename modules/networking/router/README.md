# Router

The router is a MikroTik RB4011. Its config and its policy are in
[Altirix/Mikrotik](https://github.com/Altirix/Mikrotik). This module does three things:

1. It puts the part of the router's config that the hosts decide on the router (`homelab-router apply`).
2. It copies the router's export to the `mcp-data` VM, where agents read it (`homelab-router snapshot`).
3. It writes the export into Altirix/Mikrotik, with and without its secrets (`homelab-router backup`).

## Who decides what

| On the router | Decided by | How it changes |
|---|---|---|
| DNS name of each host: `<name>.labs.internal`, `<name>.mgmt.internal`, `ionos.wg` | `homelab.deploy.host` and the host's address | `homelab-router apply` |
| `nix-config: labs: edge to <host>`: the ports that the edge proxies to on a host | the edge's `homelab.web.sites` and each host's `homelab.publish` | `homelab-router apply` |
| `nix-config: labs: <host> to <host>`: the ports that a VM opens on another | `homelab.dials`, which the service that opens them sets | `homelab-router apply` |
| All other config: zone policy, drops and their order, VLANs, WireGuard, users, keys, passwords, the C2 lists | Altirix/Mikrotik | a patch from that repo, by hand |

`homelab-router apply` changes only the names and rules of the first three rows. It never writes the other config.

`settings.nix` has the router's side: its address, the interface to the edge, the comment of each rule.
Run `homelab-router show` to see the names and rules that the hosts ask for.

## The mark

nix-config marks what it owns on the router. `owner` in `settings.nix` is the mark: `nix-config`.

| Item | Mark |
|---|---|
| DNS record | The comment is `nix-config` |
| Filter rule | The comment starts with `nix-config: ` |

| The item on the router | What `apply` does |
|---|---|
| Has the mark, and a host asks for it | Makes it as the host asks: address, ports, place |
| Has the mark, and no host asks for it | Removes it |
| Has no mark, a host asks for its name (an A record) or its comment (`labs: edge to <host>`, `labs: <host> to <host>`), and no marked item is there for that | Adopts it: the item gets the mark, and is then as the first row |
| Has no mark, all other cases | Nothing, always |

A record of another type (AAAA, CNAME) with a host's name has no mark and stays. A second marked copy of a name or
rule is removed.

So do not give the mark to a record or rule that you make by hand: the next `apply` removes it. And do not change a
marked item by hand: the next `apply` changes it back.

## How it works

| File | What |
|---|---|
| `settings.nix` | Values of the router: address, interface, comments, names of instances that are not hosts |
| `desired.nix` | Makes the names and rules from every host's config |
| `config/main.tf` | The OpenTofu config: one DNS record for each name, one filter rule for each rule |
| `config/pending.jq` | The one place that says what nix-config owns: which item on the router is which name or rule, and what the tool removes and moves itself |
| `config/router-ca.crt` | The router's certificate authority (Set up) |
| `scripts/homelab-router.sh` | The tool. `package.nix` wraps it with OpenTofu and the RouterOS provider |

A run does this:

1. It reads the router's DNS records and filter rules over REST.
2. It adopts the record or rule that is already there for a name or rule (The mark). It does not add them again.
3. It shows the plan: what OpenTofu adds and changes, then what the tool removes and moves itself.
   `apply` asks before it changes the router.
4. OpenTofu adds new rules, and changes the items that are not as wanted. An edge's rule goes above `labs: edge only
   to its sites`. A rule between VMs goes above `labs: home ssh, rdp`, so it is above every drop between VMs.
5. The tool reads the router again. It removes the marked items that no host asks for. It moves a wanted rule that
   is below its place: below a drop a rule matches nothing.
6. It reads the router once more, and fails if there is still an item to remove or move.
7. `apply` then copies the export to the `mcp-data` VM.

A second run changes nothing: `plan` then exits with 0. Exit code 2 means that the router is not as nix-config wants.

The state is in `~/.local/state/homelab-router`. It is a cache: delete it and the next run adopts all items again,
and still removes what is no longer wanted. No file there holds the password: OpenTofu's provider reads the user and
the password from the environment, so they are not in the state and not in the plan file.

`config/pending.jq` makes the list of step 5. OpenTofu does not remove items: it cannot remove what was never in
its state, and the mark gives one rule that works with and without the state. The tool stops when OpenTofu's plan
removes or replaces an item.

## Use

Run it on the deploy box, in the checkout (elsewhere `nix run .#homelab-router --`):

```sh
homelab-router plan        # what would change, changes nothing
homelab-router apply       # plan, ask, apply, then snapshot
homelab-router snapshot    # only copy the export to the mcp-data VM
homelab-router backup DIR  # write the export into DIR, a clone of Altirix/Mikrotik
homelab-router show        # the names and rules that the hosts ask for
```

Run `apply` after each of these:

| Change | What `apply` does |
|---|---|
| A new host | Adds its DNS name |
| A site on the edge that takes `from` a new host | Adds `nix-config: labs: edge to <host>` |
| A service that opens a port on another VM (`homelab.dials`): a Switchboard relay or remote runner | Adds `nix-config: labs: <host> to <host>` |
| A new published port: an MCP server with `public = true`, a Switchboard gateway | Changes the ports of the host's rule |
| A host or a port removed | Removes the name, the rule or the port |
| A marked name or rule that was changed or moved by hand | Changes it back |

Run `snapshot` after a patch from Altirix/Mikrotik, so agents see the new config.

## Set up

Do this once. The router needs these items:

| Item | Value |
|---|---|
| A certificate authority, and a certificate that it signed for `10.10.0.1` | The service `www-ssl` uses the certificate |
| Service `www-ssl` | On, and only from home (`10.10.0.0/24`) and the admin tunnel (`10.91.0.0/24`, Altirix/Mikrotik) |
| A firewall rule in the chain `input` | Accepts ssh (22) and `www-ssl` (443) from `VLAN 10 HomeNet`. Without it the router drops both, because HomeNet is not in the list `LAN` |
| A group for this tool | Policies `read`, `write`, `api` and `rest-api` only. The REST service logs in through the API, so it needs both |
| A user in that group | Allowed from home and the admin tunnel only, with a password from `openssl rand -hex 32` |

The group has no `sensitive` and no `policy`. So the user cannot read keys or passwords, and cannot change users.
It has no `ssh` also, so an ssh login as this user fails. The tool uses ssh as `admin`, for the export only.

These commands were not run on the router yet. Run them one at a time, and look at the answer of each.

1. Make a password on the deploy box:

   ```sh
   openssl rand -hex 32
   ```

2. On the router, make the certificates, the service, the firewall rule, the group and the user. Put the password in
   the `/user add` command:

   ```routeros
   /certificate add name=router-ca common-name=router-ca key-usage=key-cert-sign,crl-sign days-valid=3650
   /certificate sign router-ca
   /certificate add name=router-rest common-name=10.10.0.1 subject-alt-name=IP:10.10.0.1 key-usage=digital-signature,key-encipherment,tls-server days-valid=3650
   /certificate sign router-rest ca=router-ca
   /ip service set www-ssl certificate=router-rest available-from=10.10.0.0/24,10.91.0.0/24 disabled=no
   /ip firewall filter add chain=input action=accept protocol=tcp dst-port=22,443 in-interface="VLAN 10 HomeNet" comment="home: ssh and REST to the router" place-before=[find comment="VLAN10 WinBox"]
   /user group add name=nix-config policy=read,write,api,rest-api
   /user add name=nix-config group=nix-config address=10.10.0.0/24,10.91.0.0/24 password=<the password>
   /certificate export-certificate router-ca file-name=router-ca type=pem
   ```

3. On the deploy box, copy the certificate authority into the checkout, and commit it:

   ```sh
   scp admin@10.10.0.1:router-ca.crt modules/networking/router/config/router-ca.crt
   ```

4. Put the user and the password in the secrets:

   ```sh
   sops secrets/router.yaml   # router-username: nix-config, router-password: <the password>
   ```

5. Look at the first plan:

   ```sh
   homelab-router plan
   ```

   | The plan must | Why |
   |---|---|
   | Adopt the rules that were made by hand as `labs: edge to <host>`, and give them the mark | They are nix-config's from now on |
   | Add only the names and rules that are missing | All other items are already there |
   | Remove only names with the comment `nix-config` that you no longer use | No host asks for them. Put a name that you want to keep in `dns.extra` (`settings.nix`) |

6. Apply it:

   ```sh
   homelab-router apply
   ```

7. Remove `labs: edge reads logs` on the router. The rule `nix-config: labs: edge to logs` replaces it:

   ```routeros
   /ip firewall filter remove [find comment="labs: edge reads logs"]
   ```

8. Make the first backup ([The backup in Altirix/Mikrotik](#the-backup-in-altirixmikrotik)).

## The export for agents

The `router` MCP server on the `mcp-data` VM (`modules/services/mcp/servers/router.nix`) reads
`/var/lib/router-export/router.rsc`. `homelab-router snapshot` writes that file:

1. It runs `/export hide-sensitive` on the router over ssh, as you.
2. It joins the lines that RouterOS wrapped, and removes the secrets that are still there (see below).
3. It copies the result to the VM over ssh, as `admin`.

The server has no credential of the router and no connection to it. It reads one file. So an agent can read the
config, and nothing that an agent does there can change the router. `export_info` tells the agent how old the copy is.

### Secrets that `hide-sensitive` leaves in

`hide-sensitive` only hides the fields that RouterOS knows as secret: passwords, private keys, pre-shared keys. A key
that is a part of a URL, a comment or a script is an ordinary value, and stays in the export.

`export.redact` in `settings.nix` lists these values. Each entry has two regular expressions:

| Field | Meaning |
|---|---|
| `before` | The text in front of the secret. It stays. |
| `secret` | The secret. `REDACTED` replaces it. |

The list has two entries now: the auth key in the URL of the ThreatFox DNS adlist, and the serial number in the
export's header, which the router's DDNS name is made from.

`homelab-router export` prints the same export, without the copy to the VM.

When you add a secret to the router in a field that RouterOS does not hide, add an entry to `export.redact` first.

`homelab.mcp.router.hide` lists menus that the server leaves out of its answers. No host uses it now.

## The backup in Altirix/Mikrotik

`homelab-router backup DIR` writes two files into `DIR`, a clone of Altirix/Mikrotik. `export.files` in
`settings.nix` has their names.

| File | Content | Use |
|---|---|---|
| `rb4011.rsc` | The export without secrets, the same as `homelab-router export` | Read it, compare it, give it to an agent |
| `rb4011.secret.rsc` | `/export show-sensitive`, encrypted with sops | Put the config back on the router |

```sh
homelab-router backup ../Mikrotik
```

Then commit both files there. Run it after each change on the router.

- The key for sops comes from `.sops.yaml` in the clone. Without that file the tool writes nothing.
- The export with secrets goes from ssh to sops through pipes. It is never in a file as plain text.
- The ssh user on the router needs the policy `sensitive`. Without it the router shows no secret, and the tool stops.
- When a step fails, the files of the last backup stay as they are.

Altirix/Mikrotik's README says how to put the config back, and which items no export holds.

## Limits

| Limit | Why |
|---|---|
| Only TCP rules, from the edge's sites and `homelab.dials` | A forward (`homelab.wireguard.forwards`), and what a service does not say in `homelab.dials`, need a rule in Altirix/Mikrotik |
| One change at a time | With parallel changes the RouterOS provider (1.99.1) puts some new rules at the end of the list. The tool would move them, one change at a time keeps them in place |
| The export is a copy | It is as new as the last `apply` or `snapshot` |

`nix build .#checks.x86_64-linux.router` runs the tool against a stand-in for the router's REST API
(`tests/router.sh`).
