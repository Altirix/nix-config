# GitHub Actions runners for the private repos (modules/services/ci-runner), one job each and then a clean start. ci-2 and
# ci-3 are the same, one VM on each hypervisor: three jobs of a repo at once, and two VMs left while the third's
# hypervisor restarts.
{
  system.stateVersion = "26.11";

  homelab.vm = {
    # Builds, and NixOS VM tests with a few machines each.
    cpus = 8;
    memory = "16GiB";
    # The Nix store of the jobs: KiCad and its 3D models are several GB.
    disk = "96GiB";
    # Each job starts clean, and snapshots would keep a week of deleted builds.
    snapshots = false;
  };

  homelab.ciRunner = {
    enable = true;
    # Private repos only (README.md, Which repos), the public ones are on ci-public.
    repos = {
      control-deck.repo = "Altirix/BADAPPLE-Magic-Control-Deck";
      deploy-page.repo = "Altirix/deploy-page";
      # The controllers' firmware. Its simulators can take several GB, so with a limit. Two nightly runs at the same time
      # would not fit, so the workflows start them hours apart.
      rea-ig5236 = { repo = "Altirix/REA-IG5236"; memory = "10G"; };
      rea-ys9205 = { repo = "Altirix/REA-YS9205"; memory = "10G"; };
      rea-sm2262en = { repo = "Altirix/REA-SM2262EN"; memory = "6G"; };
    };
  };
}
