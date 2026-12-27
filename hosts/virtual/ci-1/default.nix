# The CI VM on bode, sized to the memory that is free there.
{
  imports = [ ./pool.nix ];

  homelab.vm = { cpus = 8; memory = "16GiB"; };
  homelab.ciRunner.memory = 14;
}
