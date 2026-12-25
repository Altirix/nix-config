# Working on nix-config

The homelab's NixOS flake. README.md has the layout, the checks, the secrets, how to deploy, and a table of every other
README. Read the README of each module you touch. This repo is public.

## Where things go

- A building block goes in `modules/`, off until a `homelab.*` option turns it on, with no value of the lab in it. What
  one machine needs goes in `hosts/<group>/<name>`, what every host of a type shares in `modules/<type>.nix`.
- A package that nixpkgs lacks goes in Altirix/nix-packages first. `flake.lock` here pins a commit of its `main`.
- Real config files go in `config/` next to the module, scripts in `scripts/`, not as strings in the `.nix` files.
- The router: DNS names and `nix-config: ` rules come from the hosts (`modules/networking/router/README.md`). Every other
  rule is a patch in Altirix/Mikrotik.
- A new VM test goes in `tests/`, listed in `tests/default.nix` and in README.md's table of checks.

## Before a pull request

```sh
nix fmt
nix flake check --no-build
nix build -L .#checks.x86_64-linux.policy .#checks.x86_64-linux.lint
```

- `git add` new files first, nix doesn't see them otherwise.
- README.md, Checks, says what CI runs on a pull request and what only after the merge. For the rest, start `release.yml`
  on the branch.
- Without KVM, VM tests run slowly: `claude/cloud-session.md`, with the other tricks for a cloud session.
- The pull request follows `.github/pull_request_template.md`: the hosts to deploy, in order, and the steps by hand.

## Rules

- Docs change in the same commit as the code: the module's README, and the tables in `README.md`, `hosts/README.md` and
  `modules/README.md`. They say what is true now. What was tested, and what is open, goes in `claude/`.
- Write short, plain sentences, without em dashes. A comment says why, not what.
- No secret in plain text. Secrets are in sops files, and only an admin device can open them: give the owner the `sops`
  command. README.md, Secrets, has the steps, `tests/secret-formats.toml` the formats.
- The home's public address, the router's DDNS name and its serial number never go in here. Neither does a security hole
  that is still open: tell the owner.
- The owner deploys. Never run `homelab-deploy switch` or `homelab-router apply` for them, give the commands.
- Never change a host's `system.stateVersion`, or its `hostId` or address in passing.
