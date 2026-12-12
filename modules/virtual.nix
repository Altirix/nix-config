{ config, lib, modulesPath, nodes, ... }:

# Incus VMs running on the compute hosts.
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    ./networking/labs.nix
    ./networking/labs-mesh.nix
    ./services/vgpu/guest.nix
    ./services/mcp
    ./services/balance
    ./services/inventree
    ./services/logs/collector.nix
    ./services/paperless
    ./services/partdb
    ./services/home-assistant
    ./services/sso/server.nix
    # Off until a host sets homelab.backup (services/backup/README.md), the service modules say what goes in.
    ./services/backup
  ];

  # Its size, carried by its pin profile (modules/compute.nix): set here, not with `incus config set` on the
  # instance, which would override the profile. null keeps Incus' default (1 vCPU, 1 GiB, the pool's disk size). CPUs
  # change live, memory and disk at the next restart. A disk only grows: the root partition and filesystem follow it at
  # boot (growPartition, autoResize).
  options.homelab.vm = {
    cpus = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
    };
    memory = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "4GiB";
    };
    disk = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "32GiB";
    };
  };

  config = {
    # An Incus VM's hardware, the same on every one (`nixos-generate-config --show-hardware-config` in a VM, with the
    # qemu-guest profile above).
    boot.initrd.availableKernelModules = [ "ahci" "xhci_pci" "virtio_pci" "virtio_scsi" "sd_mod" "sr_mod" ];
    nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

    # Its root disk: an ESP and an ext4 root. Disk names end up in partition labels (disk-<name>-<partition>), never
    # rename them once installed. A host's storage.nix adds data volumes, hosts/compute/*/storage.nix shows the rest.
    homelab.storage = {
      disks.root = lib.mkDefault "scsi-0QEMU_QEMU_HARDDISK_incus_root";
      boot.disks = lib.mkDefault [ "root" ];
    };

    # Address ranges: networking/README.md.
    homelab.labs = {
      gateway = "10.100.0.1";
      # The router drops input from labs, so not its resolver.
      dns = [ "1.1.1.1" "1.0.0.1" ];
    };

    # Time from the router's NTP server, the one thing labs may open on it (Altirix/Mikrotik): every zone keeps
    # its clock without reaching out, the shared zone included (Kanidm's tokens and passkeys depend on it).
    networking.timeServers = [ config.homelab.labs.gateway ];

    # A front door reaches a VM from its end of the tunnel (the router never masquerades into labs). The services
    # behind one take X-Forwarded-* and the signed-in user's name from these addresses alone.
    homelab.publish.proxies = lib.concatMap
      (node: map (address: lib.head (lib.splitString "/" address)) node.config.homelab.wireguard.address)
      (lib.filter (node: node.config.homelab.wireguard.enable or false) (lib.attrValues nodes));

    # Deploys reach a VM by its labs name (the router's DNS), only once it has an address there.
    homelab.deploy.host = lib.mkIf (config.homelab.labs.address != null) "${config.networking.hostName}.labs.internal";

    virtualisation.incus.agent.enable = lib.mkDefault true;

    networking.nftables.enable = true;
    networking.firewall.enable = true;

    # Only on the labs bridge.
    networking.firewall.allowedTCPPorts = [ 22 ];

    # `incus console` attaches to the serial port.
    boot.kernelParams = [ "console=tty1" "console=ttyS0" ];

    # A bigger disk (homelab.vm.disk) is used at the next boot: the root partition, last on the disk, grows to fill it,
    # then its filesystem.
    boot.growPartition = true;
    fileSystems."/".autoResize = true;
  };
}
