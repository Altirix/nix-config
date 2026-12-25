# Router: handoff

Read `modules/networking/router/README.md` first. This file has what a new session needs and a human does not.

Last update: 2026-12-13.

## Decisions from the owner (2026-12-13)

| Decision | Detail |
|---|---|
| Agents read the router's config, read-only | An MCP server over a copy of the export. No credential of the router on a lab VM. |
| Generate from the hosts | Only what the hosts already decide: DNS names and `labs: edge to <host>`. |
| Mark what nix-config owns | The owner chose a `nix-config` prefix on the rules' comments. The tool removes marked items that no host asks for, with or without a state. |
| Keep manual settings | The tool must keep what is set by hand on the router, secrets above all. |
| Tool | The owner asked for an infrastructure-as-code tool. OpenTofu with `terraform-routeros/routeros` was my choice. |

## State

| Item | Value |
|---|---|
| Router side | Not done. No REST user, no certificate, `www-ssl` is off. Nothing was applied to the router. |
| `config/router-ca.crt` | Not there. The tool refuses an https address without it. |
| `secrets/router.yaml` | Not there. `.sops.yaml` has its rule (admin only). |
| `mcp-data` VM | Not deployed with the `router` server. No export on it. |
| nix-packages pin | A branch commit with `routeros-export-mcp`. Pin main again after that branch merges. |
| Altirix/Mikrotik | Its branch has `.sops.yaml`, the backup and redeploy steps, and the rule for marked items. Its `rb4011.rsc` (2026-11-15) is behind the router and still holds the ThreatFox key: the owner must change that key. No `rb4011.secret.rsc` yet. |

## What was tested

| Test | Result |
|---|---|
| `checks.x86_64-linux.router`: the tool against `tests/router-fake.py` | Passed, 4 runs of 4: adopt, the mark on a rule from before it, remove without a state, remove with a state, move, no change on a second run, records of another type, second copies, snapshot, no password in the plan file |
| The first plan and apply against lists made from the real export | Passed: 7 rules adopted and marked, 3 rules and 3 names added, `pcb.labs.internal` removed, no item without the mark changed, the second plan had no changes |
| `desired.nix` against the real export | 6 generated rules are the same as the rules by hand: auth, partdb, paperless, inventree, rea, logs |
| The `router` server alone in a VM, behind mcp-proxy, with the real unit (emulated, no KVM) | Passed: no export gives a readable error, admin writes the file, the server reads it, `mcp-time` cannot read it, `mcp-router` cannot write it, a hidden menu is in no answer |
| `homelab-router snapshot` with a stand-in for ssh | Passed, and now a part of `checks.x86_64-linux.router` |
| `homelab-router backup` in `checks.x86_64-linux.router`, with a new age key and a stand-in for ssh | Passed: the secret file decrypts to the export with its keys, no secret is in a file as plain text, no `.sops.yaml` and a user without `sensitive` are refused |
| `homelab-router export` in `checks.x86_64-linux.router`, and its filters on the real export | Passed: wrapped lines joined, the ThreatFox key redacted, no long hex string left |
| `checks.x86_64-linux.mcp` with the `router` entry | Evaluated only. CI runs it. |
| `checks.x86_64-linux.lint`, `policy` | Passed |
| A real RouterOS | Not tested. No router in a cloud session. |

## Not tested, verify on the router

1. The commands of the README's Set up. They are from the manual, not from a router.
2. REST with a group that has only `read`, `write`, `api`, `rest-api`: read, add, change, remove (`DELETE`) and move.
3. The provider's requests against RouterOS 7.24. The stand-in was written from the provider's own requests.
4. `place-before` on a real `PUT`, and the move. The tool reads the router after each apply and fails when an item
   is still in the wrong place.
5. `ssh admin@10.10.0.1 '/export hide-sensitive'` without a terminal.
6. `/export show-sensitive` over ssh, and an import of that file on an empty router (Altirix/Mikrotik's README,
   Redeploy).

## Things to know

- The provider (1.99.1) drops `place-before` from some rules when it adds several at once. The rules then land at the
  end of the list, below the drop. So the tool applies with `-parallelism=1`, and `settle` moves what is still below.
- A data source for the REST lists keeps the request headers in the state, the password with them. So the tool
  reads the lists with curl, and `main.tf` reads what `pending.jq` makes of them (`current/pending.json`).
- An OpenTofu variable is written into the plan file (`plan.bin`, a zip), also a sensitive one. So the provider gets
  the user and the password from `ROS_USERNAME` and `ROS_PASSWORD`. The test unzips the plan and looks for the
  password.
- bash keeps a here-string of more than about 64 KiB in a file. So the export before redaction and the export with
  secrets only go through `printf |` pipes.
- An independent review found these, and the test now has a case for each: a record of another type with a wanted
  name was replaced, a second item with a wanted name made the state and `pending.jq` disagree, the password was in
  `plan.bin`.
- OpenTofu removes nothing. `forget` takes what is no longer wanted out of the state before each plan, and `settle`
  removes it over REST from the router's own lists (`config/pending.jq`). So there is one way to remove, with and
  without a state.
- The move is `POST /rest/ip/firewall/filter/move` with `numbers` and `destination`. That is the request that the
  provider's own `routeros_move_items` sends (seen with a server that records requests). Not run on a real router.
- The real export (2026-11-15) has one marked record that no host asks for: `pcb.labs.internal`. The first apply
  removes it.
- `nodes` in `wsl.nix` has the chromebook installers too. `desired.nix` reads options with `or`, so they do no harm.
- The REST user, the certificate and `www-ssl` are set up by hand with the README's commands, not with a patch: a
  patch must not hold a password (that repo's CLAUDE.md).

## Open

| Item | Detail |
|---|---|
| The router keeps the export fresh on its own | A scheduled `/tool fetch upload=yes` over SFTP. Not built: RouterOS' SFTP client and a hardened sshd were not tested together. |
| Rules between VMs | `homelab.dials` makes them. `labs: mcp-sandbox ships logs` is still by hand in Altirix/Mikrotik. |
| Forwards | There are none now, the owner dropped Parsec. If one comes back, `homelab.wireguard.forwards` could make its rule. |
| OpenTofu for hosts | The owner asked. My answer: incus instances and data volumes (`lxc/incus`), and public A records. Not the switch. |
