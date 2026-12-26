{ config, lib, nodes, pkgs, ... }:

# Storage servers: many disks, and an Incus of their own for the VMs that use them. Not in the cluster (compute.nix):
# no ceph, no mesh, and its VMs stay on it. The host itself serves nothing. A VM gets a directory of the big pool
# (services/shares), so a service that is taken over reaches its own directory and no other.
let
  host = config.networking.hostName;
  # The NIC and the address pins (services/incus/labs.nix), of the VMs that name this host as homelab.vm.server.
  labs = import ./services/incus/labs.nix { inherit lib nodes; };
  addresses = labs.addresses host;
  inherit (config.homelab.shares) devices;
in
{
  imports = [
    ./services/incus
    ./services/shares
  ];

  assertions = [{
    assertion = lib.all (vm: addresses ? ${vm}) (lib.attrNames devices);
    message = "storage: homelab.shares names a VM that does not have homelab.vm.server = \"${host}\" and a labs address";
  }];

  homelab = {
    # As on the hypervisors (compute.nix): the host on mgmt, its VMs on labs. Hosts set the ids and their address.
    lan = {
      enable = lib.mkDefault true;
      vlans = {
        mgmt.admin = true;
        labs-uplink = { };
      };
    };

    deploy = {
      host = "${host}.${config.homelab.lan.vlans.mgmt.domain}";
      buildOnTarget = true;
      # Restarts Incus. Alone, as the hypervisors.
      alone = true;
      settleTimeout = 300;
      rollbackAfter = 900;
    };

    # Their own disks (modules/services/monitoring).
    monitoring.metrics.smart = true;

    incus = {
      enable = lib.mkDefault true;
      cluster.enable = false;
      metrics = true;

      networks = [{
        name = "labs";
        type = "bridge";
        config = {
          "ipv4.address" = "none";
          "ipv6.address" = "none";
        };
      }];
      members.networks.labs."bridge.external_interfaces" = "labs-uplink";

      # The VMs' own disks, on SSDs: the dataset is the host's (storage.nix), Incus takes it over.
      storagePools = [{
        name = "fast";
        driver = "zfs";
        config."volume.zfs.blocksize" = "16KiB";
      }];

      projects = [{
        name = "default";
        config = {
          "restricted" = "true";
          "restricted.devices.nic" = "managed";
          "restricted.backups" = "allow";
          "restricted.snapshots" = "allow";
          # The shares, and no other directory of the host.
          "restricted.devices.disk" = "allow";
          "restricted.devices.disk.paths" = config.homelab.shares.root;
          # A graphics card for a VM that transcodes.
          "restricted.devices.gpu" = "allow";
        };
      }];

      profiles = [{
        name = "default";
        config = labs.snapshots;
        devices.root = {
          path = "/";
          pool = "fast";
          type = "disk";
          size = "32GiB";
        };
        devices.eth0 = labs.nic;
      }] ++ lib.mapAttrsToList
        (name: address: lib.recursiveUpdate (labs.profile "fast" name address) { devices = devices.${name} or { }; })
        addresses;

      oomPriorities = labs.oomPriorities host;

      instanceProfiles = lib.mapAttrs (name: _: [ name ]) addresses;

      trustedCertificates.desktop = ./compute/incus-ui-desktop.crt;
      trustedCertificates.laptop = ./compute/incus-ui-laptop.crt;
    };
  };

  environment.systemPackages = with pkgs; [
    fio
    hdparm
    iotop
    iperf3
    lsof
    pciutils
    sdparm
    sg3_utils # SAS drives: sg_format, for one that comes with 520 byte sectors
    smartmontools
    sysstat
  ];
}
