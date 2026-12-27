# The CI VM on centaurus, sized to the memory that is free there.
{
  imports = [ ../ci-1/pool.nix ];

  homelab.vm = { cpus = 12; memory = "24GiB"; };
  homelab.ciRunner.memory = 22;
}
