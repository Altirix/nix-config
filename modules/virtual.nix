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
    ./services/ci-runner
    ./services/contexthole
    ./services/finance
    ./services/github-mirror
    ./services/immich
    ./services/inventree
    ./services/bifrost
    ./services/code
    ./system/agents
    ./services/monitoring/collector.nix
    ./services/vulnerabilities/scan.nix
    ./services/open-webui
    ./services/paperless
    ./services/partdb
    ./services/sso/server.nix
    ./services/vaultwarden
    # Off until a host sets homelab.backup (services/backup/README.md), the service modules say what goes in.
    ./services/backup
  ];

  # The VM's size, carried by its pin profile (modules/compute.nix): set here, not with `incus config set` on the
  # instance, which would override the profile.
  options.homelab.vm = {
    server = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        The storage server that runs this VM (modules/storage.nix), by host name, for a VM that uses its shares. Null
        is the cluster. A VM does not move between the two by itself.
      '';
    };
    cpus = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      description = "Number of vCPUs of the VM. Null keeps the Incus default of 1. A change applies live.";
    };
    memory = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "4GiB";
      description = "Memory of the VM. Null keeps the Incus default of 1 GiB. A change applies at the next restart.";
    };
    oomPriority = lib.mkOption {
      type = lib.types.ints.between (-1000) 1000;
      default = if config.homelab.ciRunner.enable then 500 else 0;
      defaultText = lib.literalExpression "if config.homelab.ciRunner.enable then 500 else 0";
      description = ''
        Which VMs the kernel stops first when their hypervisor is out of memory: the highest goes first
        (modules/services/incus/README.md, Memory). A CI job can run again, so its VM goes before the others. A change
        applies live.
      '';
    };
    disk = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "64GiB";
      description = ''
        Size of the root disk. Null keeps the 32 GiB of the default Incus profile (modules/compute.nix). A change
        applies at the next restart.
        A disk only grows. The root partition and filesystem follow it at boot (growPartition, autoResize).
      '';
    };
    snapshots = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Snapshot the root disk each night (modules/services/incus/README.md, Snapshots). Off for a VM that is reset
        from a snapshot of its own, or whose disk holds nothing to go back to. A change applies live.
      '';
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

    boot.kernelParams = [
      # `incus console` attaches to the serial port.
      "console=tty1"
      "console=ttyS0"
      # Files in the page cache that nobody read for 10 to 20 minutes are dropped, and the balloon device hands the free
      # memory back to the hypervisor (modules/services/incus/README.md, Memory). Without it a VM grows to its limit and
      # stays there. The watermarks are parts per thousand of free memory: always on, also when the cache fills it all,
      # which is when it is needed. The quotas are per second, at most a tenth of a CPU and 1 GiB: with the default, a
      # tenth of that, it never got through the memory. Never the programs' own memory.
      "damon_reclaim.enabled=Y"
      "damon_reclaim.min_age=600000000"
      "damon_reclaim.skip_anon=Y"
      "damon_reclaim.quota_ms=100"
      "damon_reclaim.quota_sz=1073741824"
      "damon_reclaim.wmarks_high=1000"
      "damon_reclaim.wmarks_mid=999"
      "damon_reclaim.wmarks_low=0"
    ];

    # Compressed swap in memory, half its size at most: a short peak doesn't end in the OOM killer.
    zramSwap.enable = true;

    # A bigger disk (homelab.vm.disk) is used at the next boot: the root partition, last on the disk, grows to fill it,
    # then its filesystem.
    boot.growPartition = true;
    fileSystems."/".autoResize = true;
  };
}
