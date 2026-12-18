# The root disk is modules/virtual.nix's.
{
  # Switchboard's state (projects, samples, workspaces, unpushed work) on the rea-data volume, which restoring the
  # VM's snapshot leaves alone. Formatted by hand (modules/services/mcp/README.md), Switchboard won't start without
  # it, nofail so the VM still boots for ssh.
  fileSystems."/var/lib/rea" = {
    device = "/dev/disk/by-label/rea-data";
    fsType = "ext4";
    options = [ "nofail" "nodev" "nosuid" ];
  };

  services.switchboard.gateway.settings.stateDir = "/var/lib/rea/switchboard";
  # tmpfiles runs before the volume is up at boot (nofail) and on switch: make the directory again once it is mounted.
  systemd.services.switchboard-state = {
    description = "Create Switchboard's state directory on rea-data";
    requiredBy = [ "switchboard-gateway.service" "switchboard-runner.service" ];
    before = [ "switchboard-gateway.service" "switchboard-runner.service" ];
    unitConfig.RequiresMountsFor = [ "/var/lib/rea" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "/run/current-system/sw/bin/install -d -m 0700 -o switchboard -g switchboard /var/lib/rea/switchboard";
    };
  };
  systemd.services.switchboard-gateway.unitConfig.RequiresMountsFor = [ "/var/lib/rea" ];
  systemd.services.switchboard-runner.unitConfig.RequiresMountsFor = [ "/var/lib/rea" ];
}
