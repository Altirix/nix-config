# GitHub Actions runners for the public repos (modules/services/ci-runner), for jobs from their own branches only. Apart
# from ci-1 and ci-2, which have the private repos' code. What `main` builds for the cache stays on GitHub's runners:
# deploys take it from there.
{
  system.stateVersion = "26.11";

  homelab.vm = {
    # Six jobs at once: evaluating every host, and NixOS VM tests.
    cpus = 12;
    memory = "32GiB";
    # The Nix store of the jobs: every host's system, KiCad and Ghidra.
    disk = "192GiB";
    # Each job starts clean, and snapshots would keep a week of deleted builds.
    snapshots = false;
  };

  homelab.ciRunner = {
    enable = true;
    public = true;
    repos = {
      nix-config = { repo = "Altirix/nix-config"; runners = 4; };
      nix-packages = { repo = "Altirix/nix-packages"; runners = 2; };
    };
  };
}
