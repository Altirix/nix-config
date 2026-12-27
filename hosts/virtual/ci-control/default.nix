# Hands GitHub's waiting jobs to ci-1, ci-2 and ci-3 (modules/services/ci-control). Apart from them because its token has
# admin rights on the repos, and a job runs whatever a branch says.
{ lib, nodes, ... }:

let
  vms = lib.filterAttrs (_: node: node.config.homelab.ciRunner.enable or false) nodes;
in
{
  system.stateVersion = "26.11";

  homelab.ciControl = {
    enable = true;
    # The bot starts release.yml on the branch that updates flake.lock.
    authors = [ "Altirix" "github-actions[bot]" ];
    vms = lib.mapAttrs
      (_: node: {
        inherit (node.config.homelab.labs) address;
        inherit (node.config.homelab.ciRunner) memory;
        reserve = lib.mapAttrs (_: size: size.reserve) node.config.homelab.ciRunner.sizes;
      })
      vms;
  };

  # ssh to them.
  homelab.dials = lib.mapAttrs (_: _: [ 22 ]) vms;
}
