# The CI VM on andromeda, sized to the memory that is free there.
{
  imports = [ ../ci-1/pool.nix ];

  homelab.vm = { cpus = 8; memory = "12GiB"; };
  homelab.ciRunner.memory = 10;
}
