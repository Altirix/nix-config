self:
{ lib, pkgs, ... }:

# The nightly snapshots (modules/services/incus/README.md, Snapshots) in a real Incus on ZFS, with the hypervisors' own
# profiles and the clock moved from night to night. Containers stand in for the VMs, which would need nested KVM: the
# schedule, the pruning and the ZFS side are the same code. One server, no cluster.
let
  andromeda = self.nixosConfigurations.andromeda.config;
  metric = andromeda.systemd.services.incus-snapshot-metric;
  settings = name: (lib.findFirst (p: p.name == name) { } andromeda.homelab.incus.profiles).config;

  # An image with a shell that waits.
  init = pkgs.writeScript "init" ''
    #!/bin/busybox sh
    exec /bin/busybox sleep 100000000
  '';
  image = pkgs.runCommand "image.tar" { } ''
    mkdir -p image/rootfs/{bin,sbin,dev,proc,sys,etc,root,run,tmp,var}
    cp ${pkgs.pkgsStatic.busybox}/bin/busybox image/rootfs/bin/busybox
    ln -s busybox image/rootfs/bin/sh
    cp ${init} image/rootfs/sbin/init
    echo '{"architecture": "x86_64", "creation_date": 1, "properties": {"os": "none"}}' > image/metadata.yaml
    tar -C image -cf $out --owner=0 --group=0 metadata.yaml rootfs
  '';
in
{
  name = "snapshots";

  nodes.machine = {
    virtualisation = {
      cores = 4;
      memorySize = 2048;
      emptyDiskImages = [ 2048 ];
      incus = {
        enable = true;
        inherit (andromeda.virtualisation.incus) package;
        preseed = {
          storage_pools = [{ name = "nvme"; driver = "zfs"; config.source = "tank/vm"; }];
          profiles = [
            {
              name = "default";
              config = settings "default";
              devices.root = { path = "/"; pool = "nvme"; type = "disk"; };
            }
            { name = "mcp-sandbox"; config = lib.filterAttrs (key: _: lib.hasPrefix "snapshots." key) (settings "mcp-sandbox"); }
          ];
        };
      };
    };

    # Started by the test: without KVM, incus at boot takes longer than the driver waits for its shell.
    systemd.services.incus.wantedBy = lib.mkForce [ ];
    systemd.services.incus-preseed.wantedBy = lib.mkForce [ ];
    networking.useDHCP = false;

    networking.hostId = "8425e349";
    networking.nftables.enable = true;
    boot.supportedFilesystems = [ "zfs" ];
    # The test moves the clock.
    services.timesyncd.enable = false;

    systemd.services.tank = {
      requiredBy = [ "incus.service" "incus-preseed.service" ];
      before = [ "incus.service" "incus-preseed.service" ];
      path = [ pkgs.zfs ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = "zpool create tank /dev/vdb && zfs create -o mountpoint=none tank/vm";
    };

    systemd.tmpfiles.rules = [ "d ${metric.environment.DIR} 0755 root root -" ];
    systemd.services.incus-snapshot-metric = {
      environment = { inherit (metric.environment) SELF DIR PREFIX; };
      serviceConfig = { inherit (metric.serviceConfig) Type ExecStart; };
    };

    environment.etc."image.tar".source = image;
  };

  testScript = ''
    METRICS = "${metric.environment.DIR}/incus-snapshots.prom"
  '' + builtins.readFile ./snapshots.py;
}
