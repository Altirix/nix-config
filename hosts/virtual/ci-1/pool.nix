# What ci-1, ci-2 and ci-3 share: they run GitHub Actions jobs of any of the account's repos (modules/services/ci-runner),
# handed out by ci-control. One VM on each hypervisor, so two are left while the third's hypervisor restarts. Each host's
# default.nix has its cores.
{ nodes, ... }:

let
  control = nodes.ci-control.config;
  key = ../ci-control/id.pub;
in
{
  system.stateVersion = "26.11";

  homelab.vm = {
    memory = "16GiB";
    # The Nix store of the jobs: every host's system, KiCad and its 3D models, Ghidra.
    disk = "128GiB";
    # Each job starts clean, and snapshots would keep a week of deleted builds.
    snapshots = false;
  };

  homelab.ciRunner = {
    enable = true;
    memory = 14;
    inherit (control.homelab.ciControl) authors;
    control = {
      inherit (control.homelab.labs) address;
      # Made by ci-control when it first starts (modules/services/ci-control/README.md, Set up).
      key = if builtins.pathExists key then builtins.replaceStrings [ "\n" ] [ "" ] (builtins.readFile key) else null;
    };
  };
}
