{ config, lib, pkgs, nodes, ... }:

# The incus + ceph hypervisors (andromeda, bode, centaurus). Holds the cluster-wide facts,
# hosts add their own VLANs, addresses, links and disks.
let
  mesh = config.homelab.mesh;

  # The NIC and the address pins (services/incus/labs.nix).
  labs = import ./services/incus/labs.nix { inherit lib nodes; };

  # Instances that aren't hosts in this flake (Windows, vGPU guests), instance -> labs address. They configure it
  # themselves. Anything left out has no labs network.
  otherAddresses = {
    # In the work zone (networking/README.md).
    Windows-11 = "10.100.3.10";
  };

  # Virtual hosts with a static labs address, pinned to the incus instance of the same name.
  labsAddresses = otherAddresses // labs.addresses null;

  # The Incus project of each labs zone (networking/README.md), by the start of its addresses: who may reach a VM and
  # who may manage it follow the same line. What a zone's VMs may be given beyond the rest is here too.
  zones = {
    "10.100.0" = { project = "internal"; description = "What every VM may reach and what opens nothing itself: sign-in, passwords, monitoring"; };
    "10.100.1" = { project = "agents"; description = "MCP servers and coding agents, untrusted"; };
    "10.100.2" = { project = "web"; description = "Apps behind the edge"; };
    "10.100.3" = {
      project = "work";
      description = "VMs that people work in";
      config = {
        # vGPU slices (mdev), see services/vgpu/host.nix. There's no mdev-only key, this also allows passing the whole
        # card, which would take it from every vGPU guest.
        "restricted.devices.gpu" = "allow";
        # USB passthrough (e.g. a front-panel hub into the Windows VM).
        "restricted.devices.usb" = "allow";
      };
      profiles = [
        # Windows 11 Pro, see services/incus/README.md. The root disk is nvme because Windows has an inbox driver
        # for it, the virtio ones come in at first logon. The install and unattend ISOs are attached per VM, so
        # no later boot from install media can wipe it. image.os=Windows turns on the Hyper-V enlightenments but
        # is instance only, so it's passed to `incus init`.
        {
          name = "windows";
          config = {
            "limits.cpu" = "4";
            "limits.memory" = "8GiB";
          };
          devices = {
            root = {
              path = "/";
              pool = "nvme";
              type = "disk";
              size = "128GiB";
              "io.bus" = "nvme";
            };
            vtpm.type = "tpm";
          };
        }
      ];
    };
    "10.100.4" = { project = "trap"; description = "The dashboard of the ContextHole trap"; };
    "10.100.6" = { project = "ci"; description = "GitHub Actions runners"; };
  };
  zoneOf = address: lib.concatStringsSep "." (lib.take 3 (lib.splitString "." address));

  # Each project has its own copy.
  defaultProfile = {
    name = "default";
    config = labs.snapshots;
    # 32 GiB: a NixOS closure and a generation or two of it, the pool's own default filled up on llm, mcp
    # and mcp-web. A VM that needs more sets homelab.vm.disk.
    devices.root = {
      path = "/";
      pool = "nvme";
      type = "disk";
      size = "32GiB";
    };
    devices.eth0 = labs.nic;
  };

  # Instances can only attach to managed networks.
  restricted = {
    "restricted" = "true";
    "restricted.devices.nic" = "managed";
    "restricted.backups" = "allow";
    "restricted.snapshots" = "allow";
    "restricted.cluster.target" = "allow";
  };
in
{
  imports = [
    ./services/ceph
    ./networking/frr.nix
    ./networking/mesh.nix
    ./services/incus
    ./services/vgpu/host.nix
  ];

  config = {
    assertions = [
      {
        # osdIdBase below leaves 10 ids per host, an 11th disk would take the next host's first id.
        assertion = lib.length config.homelab.ceph.osdDevices <= 10;
        message = "compute: at most 10 ceph disks per host, OSD ids are nodeId * 10 + index";
      }
      {
        assertion = lib.allUnique (lib.attrValues labsAddresses);
        message = "compute: every homelab.labs.address must be unique across hosts";
      }
      {
        assertion = lib.all (name: !(nodes ? ${name})) (lib.attrNames otherAddresses);
        message = "compute: otherAddresses names a host of this flake, set its homelab.labs.address instead";
      }
      {
        assertion = lib.all (address: zones ? ${zoneOf address}) (lib.attrValues labsAddresses);
        message = "compute: a labs address is in a zone without an Incus project, add it to zones";
      }
    ];

    homelab = {
      secrets.groupFile = ../secrets/compute.yaml;

      # VLAN ids and addressing depend on the site, so hosts set them. This only wires them up.
      lan = {
        enable = lib.mkDefault true;
        vlans = {
          mgmt.admin = true;
          # Instances bridge onto this, so they never see mgmt or untagged traffic.
          labs-uplink = { };
        };
      };

      mesh = {
        enable = lib.mkDefault true;
        prefix = "10.255.0";
        mtu = 9000;
        overlay = {
          enable = true;
          interface = "labs-mesh-vx";
        };
      };

      frr = {
        enable = lib.mkDefault true;
        area = "49.0000";
        helloInterval = 2;
        helloMultiplier = 3;
        lspGenInterval = 1;
        maxLspLifetime = 65535;
        lspRefreshInterval = 65000;
      };

      # Deploys go over mgmt, each hypervisor builds its own closure. Switching one restarts ceph and incus daemons,
      # which takes longer to settle than a VM, and a rollback restarts them again, so the checks get more time.
      # One per run: ceph recovering from the last one isn't a failed unit, and two mons down lose quorum.
      deploy = {
        host = "${config.networking.hostName}.${config.homelab.lan.vlans.mgmt.domain}";
        buildOnTarget = true;
        alone = true;
        settleTimeout = 300;
        rollbackAfter = 900;
      };

      zfs.arcMax = 16 * 1024 * 1024 * 1024;

      # Their own NVMe and SATA disks (modules/services/monitoring).
      monitoring.metrics = {
        smart = true;
        # NVMe disks in USB cases that smartctl doesn't know by itself.
        smartTypes = lib.genAttrs (lib.filter (lib.hasPrefix "usb-JMicron_") (lib.attrValues config.homelab.storage.disks))
          (_: "sntjmicron");
      };

      ceph = {
        enable = lib.mkDefault true;
        fsid = "420bd11d-4495-4048-b8b0-4a84afbc25cb";

        # Every hypervisor runs a mon and mgr, all ceph traffic stays on the mesh.
        monitors = mesh.addresses;
        publicNetwork = mesh.network;

        # Bind to the loopback address so a single dead mesh link doesn't move the daemon.
        address = mesh.routerIp;

        # andromeda (nodeId 1) gets osd.10, osd.11.
        osdIdBase = mesh.nodeId * 10;

        # To the monitoring VM, with per-image metrics for incus' pool (storagePools below).
        metrics = {
          enable = true;
          rbdPools = [ "incus" ];
        };
      };

      incus = {
        enable = lib.mkDefault true;
        # Each member's instances, with its own metrics (services/incus/README.md).
        metrics = true;

        cluster = {
          address = mesh.routerIp;
          members = mesh.addresses;
          # Lowest nodeId creates the cluster, everyone else joins it.
          seed = lib.head (lib.sort (a: b: nodes.${a}.config.homelab.mesh.nodeId < nodes.${b}.config.homelab.mesh.nodeId)
            (lib.attrNames mesh.addresses));
        };

        networks = [
          {
            name = "labs";
            type = "bridge";
            config = {
              "ipv4.address" = "none";
              "ipv6.address" = "none";
            };
          }
          {
            name = "labs-mesh";
            type = "bridge";
            config = {
              "bridge.mtu" = toString mesh.overlay.mtu;
              "ipv4.address" = "none";
              "ipv6.address" = "none";
            };
          }
        ];

        # Incus takes over the zfs dataset in `source` (must have no child datasets), children inherit its recordsize.
        # volblocksize does not inherit, so zvols still need volume.zfs.blocksize.
        storagePools = [
          {
            name = "nvme";
            driver = "zfs";
            config."volume.zfs.blocksize" = "16KiB";
          }
          {
            name = "bulk";
            driver = "zfs";
            config."volume.zfs.blocksize" = "1MiB"; # capped to 128KiB for block volumes
          }
          {
            name = "ceph";
            driver = "ceph";
            config = {
              "ceph.cluster_name" = "ceph";
              "ceph.user.name" = "admin";
              "ceph.osd.pool_name" = "incus";
            };
          }
        ];

        # One per zone, with profiles of its own (Incus wants that of a restricted project). Volumes and images are the
        # default project's, so a volume stays where it is when its VM moves. Incus only takes these at a project's start.
        projects = [
          {
            # No VM belongs here, but one that did not move yet may have these devices.
            name = "default";
            config = restricted // zones."10.100.3".config;
          }
        ] ++ map
          (zone: {
            name = zone.project;
            inherit (zone) description;
            config = {
              "features.images" = "false";
              "features.profiles" = "true";
              "features.storage.volumes" = "false";
              "features.storage.buckets" = "false";
              # Not labs-mesh, it goes past the router's rules between the zones.
              "restricted.networks.access" = "labs";
            } // restricted // zone.config or { };
          })
          (lib.attrValues zones);

        # security.mac_filtering pins each NIC to its own MAC, so instances can't spoof another's MAC or forge
        # ARP/NDP with one. Instances with a static labs address also get a profile named after them that pins it
        # (security.ipv4_filtering), so no other instance can claim it.
        profiles = [
          defaultProfile
          # For VM to VM traffic over the mesh. No VM uses it: a zone that needs it gets this profile, and the network in
          # its restricted.networks.access.
          {
            name = "labs-mesh";
            devices.eth1 = {
              name = "eth1";
              network = "labs-mesh";
              type = "nic";
              "security.mac_filtering" = "true";
            };
          }
        ] ++ lib.concatMap
          (zone: map (profile: profile // { inherit (zone) project; }) ([ defaultProfile ] ++ zone.profiles or [ ]))
          (lib.attrValues zones)
        ++ lib.mapAttrsToList
          (name: address: labs.profile "nvme" name address // { inherit (zones.${zoneOf address}) project; })
          labsAddresses;

        # Remote, so every member installs Windows VMs from the same unattend ISO.
        windows.pool = "ceph";

        # The bootstrap adds the pin to the instance, so it holds even when launched with only `-p default`.
        instanceProfiles = lib.mapAttrs (name: _: [ name ]) labsAddresses;

        instanceProjects = lib.mapAttrs (_: address: zones.${zoneOf address}.project or "default") labsAddresses;

        oomPriorities = labs.oomPriorities null;

        trustedCertificates.desktop = ./compute/incus-ui-desktop.crt;
        trustedCertificates.laptop = ./compute/incus-ui-laptop.crt;
        joinCertificate = ./compute/incus-join.crt;
        members.networks = {
          labs."bridge.external_interfaces" = "labs-uplink";
          labs-mesh."bridge.external_interfaces" = mesh.overlay.interface;
        };
      };
    };

    # The three are the same AMD board.
    boot.kernelParams = [ "amd_pstate=active" ];
    boot.blacklistedKernelModules = [ "r8169" "r8168" ]; # prevent dogshit realtek "BMC" from breaking itself.
    powerManagement.cpuFreqGovernor = "powersave";

    environment.systemPackages = with pkgs; [
      # Hardware
      pciutils
      usbutils
      nvme-cli
      hdparm
      lm_sensors
      numactl

      # Network
      ethtool
      iperf3
      tcpdump
      mtr
      mstflint # ConnectX firmware

      # Storage / performance
      fio
      iotop
      sysstat
      lsof

      # Scripting
      jq
    ];
  };
}
