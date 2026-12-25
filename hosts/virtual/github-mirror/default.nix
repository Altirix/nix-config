# A copy of the GitHub repos (modules/services/github-mirror), on the storage server's big pool.
{
  system.stateVersion = "26.11";

  homelab.vm = {
    server = "baikal";
    cpus = 2;
    memory = "2GiB";
  };

  homelab.githubMirror.enable = true;
}
