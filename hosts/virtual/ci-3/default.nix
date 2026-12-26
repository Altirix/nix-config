# The private repos' CI runners on andromeda, the hypervisor with the least memory free: only the smallest long test fits.
{
  imports = [ ../ci-1/private-repos.nix ];

  homelab.vm = { cpus = 8; memory = "12GiB"; };

  homelab.ciRunner = {
    memory = "10G";
    repos.rea-sm2262en.long = "6G";
  };
}
