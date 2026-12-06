# homelab-deploy, the deploy box's tool (modules/wsl.nix, also `nix run .#homelab-deploy`). Hosts need nothing of
# it: the rollback runs with the previous generation's own nix-env and switch-to-configuration.
{ writeShellApplication, coreutils, gawk, gnused, jq, git, openssh }:

writeShellApplication {
  name = "homelab-deploy";
  # nix is the one the caller runs, as with nixos-rebuild.
  runtimeInputs = [ coreutils gawk gnused jq git openssh ];
  text = builtins.readFile ./scripts/homelab-deploy.sh;
}
