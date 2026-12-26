# What ci-1, ci-2 and ci-3 share: GitHub Actions runners for the private repos (modules/services/ci-runner), one job each
# and then a clean start. One VM on each hypervisor, so two are left while the third's hypervisor restarts. Each host's
# default.nix has its size and which long tests fit in it.
{
  system.stateVersion = "26.11";

  homelab.vm = {
    # The Nix store of the jobs: KiCad and its 3D models are several GB.
    disk = "96GiB";
    # Each job starts clean, and snapshots would keep a week of deleted builds.
    snapshots = false;
  };

  homelab.ciRunner = {
    enable = true;
    # Private repos only (README.md, Security), the public ones are on ci-public.
    repos = {
      control-deck = { repo = "Altirix/BADAPPLE-Magic-Control-Deck"; memory = "6G"; };
      deploy-page = { repo = "Altirix/deploy-page"; memory = "6G"; };
      # The controllers' firmware.
      rea-ig5236 = { repo = "Altirix/REA-IG5236"; memory = "4G"; };
      rea-ys9205 = { repo = "Altirix/REA-YS9205"; memory = "4G"; };
      rea-sm2262en = { repo = "Altirix/REA-SM2262EN"; memory = "4G"; };
    };
  };
}
