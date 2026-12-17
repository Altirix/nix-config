<!--
How to fill this in:
- Write short, active sentences. Use tables for facts and code blocks for commands.
- Keep every section. Write "None." when a section does not apply.
- Give secret names, files and commands. Never write a secret value here.
- Delete these comments before you open the pull request.
-->

## Summary

<!-- What changes and why, in two to four sentences. Link the issue or the PR this follows. -->

## Changelog

<!-- One line for each change a reader of `git log` must know. Remove a heading that has no lines. -->

### Added

-

### Changed

-

### Removed

-

### Fixed

-

## Hosts affected

<!--
Every host whose system changes. Start release.yml on the branch (`gh workflow run release.yml --ref <branch>`):
each host's job summary shows its closure diff against where the branch left main.
Redeploy: "yes", "no" (nothing in its closure changed), or "reboot" (kernel, initrd, bootloader or firmware).
-->

| Host | What changes | Redeploy |
|---|---|---|
| | | |

## Secrets

<!--
Every secret this PR adds, renames, rotates or removes. sops files: `hosts/<group>/<name>/secrets.yaml`,
`secrets/<type>.yaml`. GitHub: Actions secrets and variables of this repo or Altirix/nix-packages.

Common generate commands (tests/secret-formats.toml checks the lengths):
  WireGuard key or PSK     wg genkey / wg genpsk
  bearer token (-token-)   openssl rand -hex 32
  cookie secret            openssl rand -base64 32
  ssh deploy key           ssh-keygen -t ed25519 -N "" -C <name> -f ./<name>
  new host's age key       ssh-keyscan -t ed25519 <host> | nix run nixpkgs#ssh-to-age

A new kind of secret needs a rule in tests/secret-formats.toml.
-->

| File | Key | Action | Format | Used by |
|---|---|---|---|---|
| | | add / rotate / remove | | |

Generate and store:

```sh
<generate command>
sops <file>
```

<!-- For a new host or a new recipient, also: -->

```sh
sops updatekeys secrets/*.yaml hosts/*/*/secrets.yaml
```

## Manual steps

<!--
Steps outside this repo, in the order they must happen. Examples: a deploy key on a GitHub repo, a Kanidm group or
OAuth2 client, a DNS record, the router's config, a data migration, an API token from a vendor.
Say for each one if it comes before or after the deploy.
-->

| When | Step | Where |
|---|---|---|
| before / after deploy | | |

## Deploy after merge

<!--
Commands in the order to run them, from an up to date checkout of main.
- `homelab-deploy switch` stops at the first failure. Name hosts in the order they depend on each other.
- Hypervisors (andromeda, bode, centaurus) go one per run. Run `ceph -s` between them.
- Hosts without `homelab.deploy.host` (wsl, the SBCs) use `nixos-rebuild`.
- Say which hosts need a reboot after the switch.
-->

```sh
git switch main && git pull
homelab-deploy switch <host> <host>
homelab-deploy status
```

## Testing

<!-- What ran and what you checked. Tick only what ran. -->

- [ ] `nix flake check --no-build`
- [ ] `nix build -L .#checks.x86_64-linux.policy .#checks.x86_64-linux.lint`
- [ ] VM tests for the changed modules: <!-- names from tests/default.nix -->
- [ ] `release.yml` on the branch, every check and host <!-- link the run -->
- [ ] Deployed and checked on: <!-- host, and what you checked -->

## Risk and rollback

<!--
What can break, and how to go back. homelab-deploy rolls back a failed switch, but not state:
database schema changes, data migrations, rotated secrets, and changes outside this repo stay.
Write the manual steps to undo those.
-->

## Checklist

- [ ] Docs changed with the code (the module's README, the top README tables)
- [ ] No lab value added to Altirix/nix-packages. Lab values stay in this repo.
- [ ] New secret kinds have a rule in `tests/secret-formats.toml`
- [ ] Notes for AI sessions are in `claude/`, and no human doc links to them
- [ ] Follow-up work is in an issue: <!-- link, or "None." -->
