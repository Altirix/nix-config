# The private repos' CI runners on centaurus, the hypervisor with the most memory free: two long tests at a time.
{
  imports = [ ../ci-1/private-repos.nix ];

  homelab.vm = { cpus = 12; memory = "24GiB"; };

  homelab.ciRunner = {
    memory = "22G";
    repos.rea-ig5236.long = "10G";
    repos.rea-ys9205.long = "10G";
  };
}
