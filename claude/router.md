# Router: handoff

Read `modules/networking/router/README.md` first. This file has what a new session needs and a human does not.

Last update: 2026-12-25.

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
| Router side | Done. The export of 2026-12-24 has the REST user's group, `www-ssl` with its certificate, and the marked names and rules that `apply` made. |
| `config/router-ca.crt` | There. The tool refuses an https address without it. |
| `secrets/router.yaml` | There, for the admin devices only. |
| `mcp-data` VM | Runs the `router` server. Its `export_info` says how old the export is. |
| Altirix/Mikrotik | `rb4011.rsc` and `rb4011.secret.rsc` come from `homelab-router backup`. |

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
| A real RouterOS | Not in a check: no router in a cloud session. The owner has run `apply` and `backup` on it. |

## Not known from the router

1. The move of a rule and `place-before` on a real `PUT`. The tool reads the router after each apply and fails when an
   item is still in the wrong place.
2. An import of `/export show-sensitive` on an empty router (Altirix/Mikrotik's README, Redeploy).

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
- `nodes` in `wsl.nix` has the chromebook installers too. `desired.nix` reads options with `or`, so they do no harm.
- The REST user, the certificate and `www-ssl` are set up by hand with the README's commands, not with a patch: a
  patch must not hold a password (that repo's CLAUDE.md).

## Open

| Item | Detail |
|---|---|
| The router keeps the export fresh on its own | A scheduled `/tool fetch upload=yes` over SFTP. Not built: RouterOS' SFTP client and a hardened sshd were not tested together. |
| Rules between VMs | `homelab.dials` makes them (since nix-config #129 also mcp-data to paperless, dev to llm, monitoring to contexthole). `labs: mcp-sandbox ships logs` is still by hand in Altirix/Mikrotik. |
| Forwards | There are none now, the owner dropped Parsec. If one comes back, `homelab.wireguard.forwards` could make its rule. |
| OpenTofu for hosts | The owner asked. My answer: incus instances and data volumes (`lxc/incus`), and public A records. Not the switch. |
