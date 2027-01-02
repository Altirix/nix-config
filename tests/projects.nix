self:
{ lib, pkgs, ... }:

# The Incus projects (modules/services/incus/README.md, Projects) in a real Incus on ZFS, with the hypervisors' own
# projects, profiles and scripts: VMs that ran before the split move to their project and stay what they were. Containers
# stand in for the VMs, which would need nested KVM. One server, no cluster.
let
  andromeda = self.nixosConfigurations.andromeda.config;
  inherit (andromeda.homelab) incus;
  bootstrap = andromeda.systemd.services.incus-bootstrap;
  metric = andromeda.systemd.services.incus-snapshot-metric;
  command = name: lib.findFirst (p: lib.getName p == name) (throw "no ${name}") andromeda.environment.systemPackages;

  # What a hypervisor applies, without what only its disks and its uplink have.
  preseed = projects: profiles: (pkgs.formats.json { }).generate "preseed.json" {
    networks = map (n: n // { config = removeAttrs n.config [ "bridge.mtu" ]; }) incus.networks;
    storage_pools = [{ name = "nvme"; driver = "zfs"; config.source = "tank/vm"; }];
    inherit projects profiles;
  };

  # An image with a shell that waits, and stops when Incus asks.
  init = pkgs.writeScript "init" ''
    #!/bin/busybox sh
    trap 'exit 0' PWR
    /bin/busybox sleep 100000000 &
    wait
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
  name = "projects";

  nodes.machine = {
    virtualisation = {
      cores = 4;
      memorySize = 2048;
      emptyDiskImages = [ 2048 ];
      incus = {
        enable = true;
        inherit (andromeda.virtualisation.incus) package;
      };
    };

    # Started by the test: without KVM, incus at boot takes longer than the driver waits for its shell.
    systemd.services.incus.wantedBy = lib.mkForce [ ];
    networking.useDHCP = false;

    networking.hostId = "8425e349";
    networking.nftables.enable = true;
    boot.supportedFilesystems = [ "zfs" ];
    environment.systemPackages = [ pkgs.jq (command "incus-to-project") (command "incus-ssh-proxy") ];

    systemd.services = {
      tank = {
        requiredBy = [ "incus.service" ];
        before = [ "incus.service" ];
        path = [ pkgs.zfs ];
        serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
        script = "zpool create tank /dev/vdb && zfs create -o mountpoint=none tank/vm";
      };

      # As a server without a cluster (SEED).
      bootstrap = {
        environment = {
          SEED = "";
          CERTIFICATES = "";
          WINDOWS_UNATTEND = "";
          METRICS_CERT = "";
          inherit (bootstrap.environment) INSTANCE_PROFILES;
        };
        serviceConfig = { Type = "oneshot"; EnvironmentFile = "/run/bootstrap"; };
        inherit (bootstrap) script;
      };

      incus-snapshot-metric = {
        environment = { inherit (metric.environment) SELF DIR PREFIX; };
        serviceConfig = { inherit (metric.serviceConfig) Type ExecStart; };
      };
    };
    systemd.tmpfiles.rules = [ "d ${metric.environment.DIR} 0755 root root -" ];

    environment.etc = {
      "image.tar".source = image;
      "before.json".source = preseed
        (lib.filter (p: p.name == "default") incus.projects)
        (lib.attrValues (lib.mapAttrs (_: p: removeAttrs (lib.head p) [ "project" ]) (lib.groupBy (p: p.name) incus.profiles)));
      "after.json".source = preseed incus.projects incus.profiles;
    };
  };

  testScript = ''
    METRICS = "${metric.environment.DIR}/incus-snapshots.prom"
    PROJECTS = ${builtins.toJSON incus.instanceProjects}
  '' + builtins.readFile ./projects.py;
}
