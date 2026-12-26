# The private repos' CI runners on bode, with one long test at a time.
{
  imports = [ ./private-repos.nix ];

  homelab.vm = { cpus = 8; memory = "16GiB"; };

  homelab.ciRunner = {
    memory = "14G";
    repos.rea-ig5236.long = "10G";
  };
}
