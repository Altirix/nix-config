{ config, lib, pkgs, ... }:

let
  cfg = config.homelab.ceph;
  host = config.networking.hostName;
  inherit (pkgs) ceph;

  osds = lib.imap0
    (i: device: {
      id = toString (cfg.osdIdBase + i);
      inherit device;
    })
    cfg.osdDevices;

  bootstrapScript = name: runtimeInputs: pkgs.writeShellApplication {
    inherit name;
    runtimeInputs = [ ceph pkgs.coreutils ] ++ runtimeInputs;
    text = builtins.readFile ./scripts/${name}.sh;
  };

  # Daemons skip start until their keyring exists, these create it then start them.
  bootstrap = { daemon, script, environment }: {
    description = "Bootstrap ${daemon}";
    inherit environment;
    path = [ pkgs.systemd ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "ceph.target" ];
    # Retries until enough mons are up for quorum, without blocking switch.
    startLimitIntervalSec = 0;
    serviceConfig = {
      Type = "simple";
      Restart = "on-failure";
      RestartSec = 15;
    };
    script = ''
      ${lib.getExe script}
      systemctl start --no-block ${daemon}.service
    '';
  };
in
{
  options.homelab.ceph = {
    enable = lib.mkEnableOption "a ceph mon, mgr and this host's OSDs";

    fsid = lib.mkOption {
      type = lib.types.str;
      description = "The ceph cluster id.";
    };

    monitors = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      description = "Each mon in the cluster, name to address. The same on each host.";
    };

    publicNetwork = lib.mkOption {
      type = lib.types.str;
      description = "The ceph public network.";
    };

    clusterNetwork = lib.mkOption {
      type = lib.types.str;
      default = cfg.publicNetwork;
      description = "The ceph cluster network.";
    };

    address = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Address the daemons bind to. null: ceph picks an interface.";
    };

    osdDevices = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.homelab.storage.ceph.devices;
      description = "Devices for the OSDs of this host, one OSD on each device.";
    };

    osdIdBase = lib.mkOption {
      type = lib.types.ints.unsigned;
      description = ''
        The first OSD id of this host. An OSD id is osdIdBase plus the index of its device in osdDevices. The ids must
        not overlap between hosts.
      '';
    };

    metrics = {
      enable = lib.mkEnableOption ''
        the mgr's prometheus module on 127.0.0.1:9283, scraped by vmagent (homelab.monitoring.metrics.scrape.ceph).
        Only the active mgr reports
      '';
      rbdPools = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "rbd" ];
        description = "Pools whose RBD images get metrics of their own (I/O and latency per image).";
      };
    };

    keyringFile = lib.mkOption {
      type = lib.types.path;
      default = config.homelab.secrets.groupFile;
      description = ''
        sops file that holds ceph-mon-keyring ([mon.]) and ceph-admin-keyring ([client.admin]). Both seed the mon
        auth database.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = cfg.monitors ? ${host};
      message = "ceph: every ceph host runs a mon, list it in homelab.ceph.monitors";
    }];

    services.ceph = {
      enable = true;
      client.enable = true; # puts the ceph client on incus' PATH

      global = {
        inherit (cfg) fsid;
        monInitialMembers = lib.concatStringsSep ", " (lib.attrNames cfg.monitors);
        monHost = lib.concatStringsSep ", " (lib.attrValues cfg.monitors);
        inherit (cfg) publicNetwork clusterNetwork;
      };

      extraConfig = {
        "auth_allow_insecure_global_id_reclaim" = "false";
      } // lib.optionalAttrs (cfg.address != null) {
        "public_addr" = cfg.address;
        "cluster_addr" = cfg.address;
      };

      mon = {
        enable = true;
        daemons = [ host ];
      };

      mgr = {
        enable = true;
        daemons = [ host ];
      };

      osd = {
        enable = osds != [ ];
        daemons = map (osd: osd.id) osds;
      };
    };

    environment.systemPackages = [ ceph ];

    # The job name and cluster label Ceph's own alerts and dashboards expect (modules/services/monitoring). Ceph's
    # metadata series carry their own `instance`, which is kept.
    homelab.monitoring.metrics.scrape.ceph = lib.mkIf cfg.metrics.enable {
      port = 9283;
      honorLabels = true;
      labels.cluster = "ceph";
    };

    sops.secrets."ceph-mon-keyring" = {
      sopsFile = cfg.keyringFile;
      key = "ceph-mon-keyring";
    };

    # Only client.admin: incus hands qemu the first key in this file, a [mon.] above it breaks VMs on ceph.
    sops.secrets."ceph-admin-keyring" = {
      sopsFile = cfg.keyringFile;
      key = "ceph-admin-keyring";
      path = "/etc/ceph/ceph.client.admin.keyring";
    };

    # Only the OSD partitions hold LVM, never activate VGs inside guest rbd/zvol disks.
    environment.etc."lvm/lvm.conf".text = lib.mkIf (osds != [ ]) ''
      devices/global_filter = [ ${lib.concatMapStrings (device: ''"a|^${device}$|", '') cfg.osdDevices}"r|.*|" ]
    '';

    systemd.tmpfiles.settings."10-ceph"."/var/log/ceph".d = {
      user = "ceph";
      group = "ceph";
    };

    # A host that runs its VMs short of memory (incus/README.md, Memory) loses a VM before a daemon: a VM can be
    # started again, a lost OSD makes the cluster move data.
    systemd.services = lib.genAttrs
      ([ "ceph-mon-${host}" "ceph-mgr-${host}" ] ++ map (osd: "ceph-osd-${osd.id}") osds)
      (_: { serviceConfig = { OOMScoreAdjust = -900; }; })
    // {
      "ceph-mon-${host}-bootstrap" = bootstrap {
        daemon = "ceph-mon-${host}";
        script = bootstrapScript "ceph-mon-bootstrap" [ ];
        environment = {
          MON_ID = host;
          FSID = config.services.ceph.global.fsid;
          MONS = toString (lib.mapAttrsToList (name: ip: "${name}=${ip}") cfg.monitors);
          MON_KEYRING = config.sops.secrets."ceph-mon-keyring".path;
          ADMIN_KEYRING = config.sops.secrets."ceph-admin-keyring".path;
        };
      };

      "ceph-mgr-${host}-bootstrap" = bootstrap {
        daemon = "ceph-mgr-${host}";
        script = bootstrapScript "ceph-mgr-bootstrap" [ ];
        environment.MGR_ID = host;
      };
    }
    // lib.optionalAttrs cfg.metrics.enable {
      # Cluster-wide settings, every host sets the same values. Retries until quorum like the bootstraps.
      ceph-mgr-prometheus = {
        description = "Ceph mgr prometheus module";
        environment = {
          RBD_POOLS = lib.concatStringsSep "," cfg.metrics.rbdPools;
          # Not root: a user made at start, with only the admin key that systemd hands it.
          CEPH_ARGS = "--keyring=%d/admin-keyring";
        };
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        wantedBy = [ "ceph.target" ];
        restartTriggers = [ (lib.concatStringsSep "," cfg.metrics.rbdPools) ];
        startLimitIntervalSec = 0;
        serviceConfig = {
          Type = "simple";
          Restart = "on-failure";
          RestartSec = 15;
          ExecStart = lib.getExe (bootstrapScript "ceph-mgr-prometheus" [ pkgs.jq ]);
          DynamicUser = true;
          LoadCredential = [ "admin-keyring:${config.sops.secrets."ceph-admin-keyring".path}" ];
        };
      };
    }
    // lib.optionalAttrs (osds != [ ]) {
      # OSD dirs are tmpfs, so ceph-volume has to rebuild them every boot.
      "ceph-osd-activate" = {
        description = "Activate Ceph OSDs";
        path = [ ceph pkgs.lvm2 pkgs.util-linux pkgs.coreutils ];
        after = [ "local-fs.target" ];
        before = map (osd: "ceph-osd-${osd.id}.service") osds;
        requiredBy = map (osd: "ceph-osd-${osd.id}.service") osds;
        restartIfChanged = false; # re-running under live OSDs remounts their dirs
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = "ceph-volume lvm activate --all --no-systemd";
      };
    }
    // lib.listToAttrs (map
      (osd: lib.nameValuePair "ceph-osd-${osd.id}-bootstrap" (bootstrap {
        daemon = "ceph-osd-${osd.id}";
        script = bootstrapScript "ceph-osd-bootstrap" [ pkgs.lvm2 pkgs.util-linux ];
        environment = {
          OSD_ID = osd.id;
          OSD_DEVICE = osd.device;
        };
      }))
      osds);
  };
}
