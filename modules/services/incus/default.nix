{ config, lib, pkgs, ... }:

let
  cfg = config.homelab.incus;
  host = config.networking.hostName;
  json = pkgs.formats.json { };
  inherit (lib) mkOption types;

  entities = types.listOf (types.attrsOf types.anything);
  memberKeys = types.attrsOf (types.attrsOf types.str);

  clustered = cfg.cluster.enable;
  onCeph = lib.any (pool: pool.driver or null == "ceph") cfg.storagePools;
  address = "${cfg.cluster.address}:8443";

  # Trusted cluster-wide, re-adding one through preseed fails, so the bootstrap adds missing ones.
  certificates = cfg.trustedCertificates // lib.optionalAttrs clustered {
    incus-join = cfg.joinCertificate; # lets a new member fetch its own join token
  };

  member = kind: e: cfg.members.${kind}.${e.name} or { };
  withMember = kind: map (e: e // { config = e.config // member kind e; });
  memberConfig = kind: entity: map (e: lib.mapAttrsToList
    (key: value: {
      inherit entity key value;
      inherit (e) name;
    })
    (member kind e));

  # Cluster-wide state, applied on every member every start.
  preseed = {
    config."core.https_address" = ":8443";
    inherit (cfg) networks profiles projects;
    storage_pools = cfg.storagePools;
  } // lib.optionalAttrs (!clustered) {
    # No other member to keep them from.
    networks = withMember "networks" cfg.networks;
    storage_pools = withMember "storagePools" cfg.storagePools;
  };

  # Single member, so the per host keys go straight onto the networks and pools.
  seedPreseed = preseed // {
    config = preseed.config // { "cluster.https_address" = address; };
    networks = withMember "networks" cfg.networks;
    storage_pools = withMember "storagePools" cfg.storagePools;
    cluster = {
      enabled = true;
      server_name = host;
    };
  };

  # cluster_token is filled in by the bootstrap script.
  joinPreseed.cluster = {
    enabled = true;
    server_name = host;
    server_address = address;
    member_config = lib.flatten (memberConfig "networks" "network" cfg.networks
      ++ memberConfig "storagePools" "storage-pool" cfg.storagePools);
  };

  # Bridges and their uplinks, instances only ever live behind these.
  uplinks = lib.concatMap (n: lib.splitString "," (member "networks" n)."bridge.external_interfaces")
    (lib.filter (n: member "networks" n ? "bridge.external_interfaces") cfg.networks);
  instanceInterfaces = map (n: n.name) cfg.networks ++ uplinks;
  bridges = map (n: n.name) (lib.filter (n: n.type or "bridge" == "bridge") cfg.networks);

  nftSet = names: "{ ${lib.concatMapStringsSep ", " (i: ''"${i}"'') names} }";

  # Answer file, first logon scripts and the virtio guest drivers. The install ISO stays as Microsoft ships it,
  # the root disk is nvme and the media usb, which Windows has inbox drivers for.
  autounattend = pkgs.writeText "autounattend.xml" (builtins.replaceStrings
    [ "@language@" ]
    [ cfg.windows.language ]
    (builtins.readFile ./config/windows/autounattend.xml));
  windowsUnattend = pkgs.runCommand "windows-unattend.iso" { nativeBuildInputs = [ pkgs.xorriso ]; } ''
    mkdir root
    cp ${autounattend} root/autounattend.xml
    cp ${./scripts/windows/setup.ps1} root/setup.ps1
    cp ${./scripts/windows/debloat.ps1} root/debloat.ps1
    cp ${pkgs.virtio-win}/virtio-win-gt-x64.msi root/
    xorriso -as mkisofs -J -R -V UNATTEND -o $out root
  '';

  bootstrapScript = pkgs.writeShellApplication {
    name = "incus-bootstrap";
    runtimeInputs = [ config.virtualisation.incus.package pkgs.jq pkgs.openssl pkgs.coreutils pkgs.bash ];
    text = builtins.readFile ./scripts/incus-bootstrap.sh;
  };

  # Metrics of this member's instances (README.md, Metrics): a client certificate made on the host, trusted as
  # type metrics, and vmagent reading /1.0/metrics with it.
  metricsDir = "/var/lib/incus-metrics";
  metricsName = "metrics-${host}";
  metricsCertScript = pkgs.writeShellApplication {
    name = "incus-metrics-cert";
    runtimeInputs = [ pkgs.openssl pkgs.coreutils ];
    text = builtins.readFile ./scripts/incus-metrics-cert.sh;
  };

  # When each instance last got its daily snapshot (README.md, Snapshots), next to the metrics above.
  textfileDir = config.homelab.monitoring.metrics.textfileDir or null;
  snapshotMetricScript = pkgs.writeShellApplication {
    name = "incus-snapshot-metric";
    runtimeInputs = [ config.virtualisation.incus.package pkgs.jq pkgs.coreutils ];
    text = builtins.readFile ./scripts/incus-snapshot-metric.sh;
  };

  oomPriorityScript = pkgs.writeShellApplication {
    name = "incus-oom-priority";
    runtimeInputs = [ pkgs.coreutils ];
    text = builtins.readFile ./scripts/incus-oom-priority.sh;
  };

  toProjectScript = pkgs.writeShellApplication {
    name = "incus-to-project";
    runtimeInputs = [ config.virtualisation.incus.package pkgs.jq ];
    runtimeEnv.PROJECTS = toString (lib.mapAttrsToList (name: project: "${name}=${project}") cfg.instanceProjects);
    text = builtins.readFile ./scripts/incus-to-project.sh;
  };

  # Other members reach this member's VMs through the relay, see incus-ssh-proxy.sh.
  relayPort = 2222;
  peers = lib.optionalAttrs clustered (lib.filterAttrs (name: _: name != host) cfg.cluster.members);

  sshProxyScript = pkgs.writeShellApplication {
    name = "incus-ssh-proxy";
    runtimeInputs = [ config.virtualisation.incus.package pkgs.jq pkgs.coreutils pkgs.socat ];
    runtimeEnv = {
      # Where a server on its own says its instances run.
      SELF = if clustered then host else "none";
      MEMBERS = toString (lib.mapAttrsToList (name: address: "${name}=${address}") (lib.optionalAttrs clustered cfg.cluster.members));
      RELAY_PORT = toString relayPort;
    };
    text = builtins.readFile ./scripts/incus-ssh-proxy.sh;
  };
in
{
  options.homelab.incus = {
    enable = lib.mkEnableOption "an incus cluster member, or a server on its own";

    cluster = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Create or join the cluster. Off: a server on its own, with its own instances. It needs no join key, and
          the other `cluster` options are not read.
        '';
      };

      address = mkOption {
        type = types.str;
        description = "Address of this member, without a port. Peers reach it here on port 8443.";
      };

      members = mkOption {
        type = types.attrsOf types.str;
        description = "Each member of the cluster, name to address.";
      };

      seed = mkOption {
        type = types.str;
        description = "Name of the member that creates the cluster. The other members join it.";
      };
    };

    networks = mkOption {
      type = entities;
      default = [ ];
      description = ''
        Networks, as entries of the incus preseed. They are cluster-wide, the same on each member. Per host keys go in
        `members.networks`.
      '';
    };

    storagePools = mkOption {
      type = entities;
      default = [ ];
      description = ''
        Storage pools, as entries of the incus preseed. They are cluster-wide, the same on each member. Per host keys
        go in `members.storagePools`.
      '';
    };

    projects = mkOption {
      type = entities;
      default = [ ];
      description = "Projects, as entries of the incus preseed. They are cluster-wide, the same on each member.";
    };

    profiles = mkOption {
      type = entities;
      default = [ ];
      description = "Profiles, as entries of the incus preseed. They are cluster-wide, the same on each member.";
    };

    members = {
      networks = mkOption {
        type = memberKeys;
        default = { };
        example = { labs."bridge.external_interfaces" = "labs-uplink"; };
        description = ''
          Per host keys of networks, network name to keys. Set on create and through member_config on join, never in
          the cluster-wide preseed.
        '';
      };
      storagePools = mkOption {
        type = memberKeys;
        default = { };
        example = { nvme.source = "nvme-zfs-mirror2/vm"; };
        description = ''
          Per host keys of storage pools, pool name to keys. Set on create and through member_config on join, never
          in the cluster-wide preseed.
        '';
      };
    };

    instanceProfiles = mkOption {
      type = types.attrsOf (types.listOf types.str);
      default = { };
      description = ''
        Instance name to the profiles it must carry, e.g. an address pin. The bootstrap adds them once the instance
        exists.
      '';
    };

    instanceProjects = mkOption {
      type = types.attrsOf types.str;
      default = { };
      example = { build = "ci"; };
      description = ''
        Instance name to the project it belongs in. Nothing moves by itself: `incus-to-project <vm>` does it, with the
        VM off meanwhile (README.md, Projects).
      '';
    };

    windows = {
      pool = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Pool the Windows unattend ISO is imported into as `windows-unattend`, a remote one so every member sees it. null skips it.";
      };

      language = mkOption {
        type = types.str;
        default = "en-GB";
        description = "Windows setup and display language, the install ISO has to carry it (en-GB is \"English International\").";
      };
    };

    trustedCertificates = mkOption {
      type = types.attrsOf types.path;
      default = { };
      description = ''
        Certificates the cluster trusts, name to certificate file. The bootstrap adds missing ones at each start.
      '';
    };

    joinCertificate = mkOption {
      type = types.path;
      description = ''
        Client certificate that the cluster trusts as `incus-join`. With incus-join-key, a new member uses it to get
        its own join token.
      '';
    };

    metrics = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Send the metrics of this member's instances (CPU, memory, disk, network, processes) with the host's own. In a
        cluster each member reports only its own instances.
      '';
    };

    oomPriorities = mkOption {
      type = types.attrsOf (types.ints.between (-1000) 1000);
      default = { };
      example = { build = 500; };
      description = ''
        VM name to its OOM score adjustment: when the host is out of memory, the kernel stops the VM with the highest
        score first. A VM's score is its share of the host's memory in thousandths, plus this. Not named here: 0.
      '';
    };

    snapshotPrefix = mkOption {
      type = types.str;
      default = "daily-";
      description = ''
        How the names of scheduled snapshots start (`snapshots.pattern` in the profiles). With `metrics`, the time of
        each instance's newest one is reported.
      '';
    };

    joinKeyFile = mkOption {
      type = types.path;
      default = config.homelab.secrets.groupFile;
      description = "sops file holding incus-join-key.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !clustered || cfg.cluster.members ? ${cfg.cluster.seed};
        message = "incus: cluster.seed must be one of cluster.members";
      }
      {
        assertion = lib.all (name: lib.elem name (map (e: e.name) cfg.networks)) (lib.attrNames cfg.members.networks)
          && lib.all (name: lib.elem name (map (e: e.name) cfg.storagePools)) (lib.attrNames cfg.members.storagePools);
        message = "incus: members.* names a network or storage pool that isn't defined";
      }
      {
        assertion = lib.allUnique (map (p: "${p.project or "default"}/${p.name}") cfg.profiles);
        message = "incus: profile names must be unique in a project";
      }
      {
        assertion = lib.all (name: lib.elem name (map (p: p.name) cfg.profiles)) (lib.concatLists (lib.attrValues cfg.instanceProfiles));
        message = "incus: instanceProfiles names a profile that isn't defined";
      }
      {
        assertion = lib.all (project: lib.elem project (map (p: p.name) cfg.projects)) (lib.attrValues cfg.instanceProjects);
        message = "incus: instanceProjects names a project that isn't defined";
      }
      {
        assertion = cfg.windows.pool == null || lib.elem cfg.windows.pool (map (p: p.name) cfg.storagePools);
        message = "incus: windows.pool names a storage pool that isn't defined";
      }
      {
        assertion = cfg.windows.pool == null || lib.any (p: p.name == cfg.windows.pool && p.driver == "ceph") cfg.storagePools;
        message = "incus: windows.pool has to be a ceph pool, every member imports into it";
      }
    ];

    virtualisation.incus = {
      enable = true;
      ui.enable = true;
      package = pkgs.incus;
    };

    sops.secrets."incus-join-key" = lib.mkIf clustered {
      sopsFile = cfg.joinKeyFile;
      key = "incus-join-key";
    };

    # Bootstraps or joins the cluster, applies the cluster-wide preseed, then the instance profiles.
    # Retries until a member hands out a token and the mons have quorum for the ceph pool, without blocking switch.
    systemd.services.incus-bootstrap = {
      description = "Incus cluster bootstrap and preseed";
      wantedBy = [ "incus.service" ];
      after = [ "incus.service" "network-online.target" ];
      wants = [ "network-online.target" ];
      bindsTo = [ "incus.service" ];
      partOf = [ "incus.service" ];
      environment = {
        SERVER_NAME = host;
        SEED = lib.optionalString clustered cfg.cluster.seed;
        PEERS = toString (lib.attrValues peers);
        SEED_PRESEED = lib.optionalString clustered (json.generate "incus-seed-preseed.json" seedPreseed);
        JOIN_PRESEED = lib.optionalString clustered (json.generate "incus-join-preseed.json" joinPreseed);
        PRESEED = json.generate "incus-preseed.json" preseed;
        CERTIFICATES = toString (lib.mapAttrsToList (name: cert: "${name}=${cert}") certificates);
        INSTANCE_PROFILES = toString (lib.mapAttrsToList (name: profiles: "${name}=${lib.concatStringsSep "," profiles}") cfg.instanceProfiles);
        WINDOWS_UNATTEND = lib.optionalString (cfg.windows.pool != null) "${cfg.windows.pool} windows-unattend ${windowsUnattend}";
        JOIN_CERT = lib.optionalString clustered "${cfg.joinCertificate}";
        JOIN_KEY = lib.optionalString clustered config.sops.secrets."incus-join-key".path;
        METRICS_CERT = lib.optionalString cfg.metrics "${metricsDir}/cert.pem";
        METRICS_NAME = metricsName;
      };
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "simple";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = 15;
      };
      script = lib.getExe bootstrapScript;
    };

    # The VMs may be given more memory than the host has (README.md, Memory). When it runs out, the daemon is not what
    # goes: without it, no VM can be stopped or started. It gives its VMs a score of their own.
    systemd.services.incus.serviceConfig.OOMScoreAdjust = -900;

    systemd.services.incus-oom-priority = lib.mkIf (cfg.oomPriorities != { }) {
      description = "Which VMs the kernel stops first when memory runs out";
      after = [ "incus.service" ];
      startAt = "minutely";
      environment = {
        PRIORITIES = toString (lib.mapAttrsToList (name: score: "${name}=${toString score}") cfg.oomPriorities);
        RUN_DIR = "/run/incus";
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe oomPriorityScript;
        # Not its start and end every minute, only a VM that got its score.
        LogLevelMax = "notice";
      };
    };

    # The metrics client certificate, before the bootstrap trusts it and vmagent loads it.
    systemd.services.incus-metrics-cert = lib.mkIf cfg.metrics {
      description = "Incus metrics client certificate";
      before = [ "incus-bootstrap.service" "vmagent.service" ];
      requiredBy = [ "incus-bootstrap.service" "vmagent.service" ];
      environment = {
        DIR = metricsDir;
        NAME = metricsName;
      };
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe metricsCertScript;
        StateDirectory = "incus-metrics";
        StateDirectoryMode = "0700";
      };
    };

    systemd.services.incus-snapshot-metric = lib.mkIf (cfg.metrics && textfileDir != null) {
      description = "Age of the instances' snapshots, for monitoring";
      after = [ "incus.service" ];
      startAt = "hourly";
      environment = {
        SELF = host;
        DIR = textfileDir;
        PREFIX = cfg.snapshotPrefix;
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe snapshotMetricScript;
      };
    };

    # vmagent runs as a user of its own made at start, systemd hands it the key. The server's certificate isn't
    # checked: it's this host, on loopback.
    systemd.services.vmagent.serviceConfig.LoadCredential = lib.mkIf cfg.metrics
      [ "incus-metrics-cert:${metricsDir}/cert.pem" "incus-metrics-key:${metricsDir}/key.pem" ];
    homelab.monitoring.metrics.extraScrapeConfigs = lib.mkIf cfg.metrics [{
      job_name = "incus";
      scheme = "https";
      metrics_path = "/1.0/metrics";
      tls_config = {
        cert_file = "/run/credentials/vmagent.service/incus-metrics-cert";
        key_file = "/run/credentials/vmagent.service/incus-metrics-key";
        insecure_skip_verify = true;
      };
      static_configs = [{
        targets = [ "127.0.0.1:8443" ];
        labels.instance = host;
      }];
    }];

    # `ssh <instance>.incus` reaches a VM on any member over vsock, also as a nixos-anywhere target. The same name
    # works from other machines through a member (README.md).
    # On PATH so other machines can use it as `ProxyCommand ssh admin@<member> incus-ssh-proxy %h %p`.
    # Host keys aren't pinned, an installer makes new ones every boot and vsock never leaves the cluster.
    environment.systemPackages = [ sshProxyScript ] ++ lib.optional (cfg.instanceProjects != { }) toProjectScript;
    programs.ssh.extraConfig = ''
      Host *.incus
        ProxyCommand ${lib.getExe sshProxyScript} %h %p
        CheckHostIP no
        StrictHostKeyChecking no
        UserKnownHostsFile /dev/null
    '';

    # Relay for the other members, only reaches sshd of VMs on this member. Mesh only, peers only.
    systemd.sockets.incus-ssh-relay = lib.mkIf clustered {
      description = "Relay ssh to local incus VMs for other members";
      wantedBy = [ "sockets.target" ];
      listenStreams = [ "${cfg.cluster.address}:${toString relayPort}" ];
      socketConfig = {
        Accept = true;
        FreeBind = true;
        IPAddressDeny = "any";
        IPAddressAllow = lib.attrValues peers;
        MaxConnectionsPerSource = 16;
      };
    };

    systemd.services."incus-ssh-relay@" = lib.mkIf clustered {
      description = "Relay ssh to a local incus VM";
      serviceConfig = {
        ExecStart = "${lib.getExe sshProxyScript} --serve";
        StandardInput = "socket";
        StandardError = "journal";
        DynamicUser = true;
        SupplementaryGroups = [ "incus-admin" ];
        # Only the incus socket and vsock, the connection itself comes from the socket unit.
        RestrictAddressFamilies = [ "AF_UNIX" "AF_VSOCK" ];
        # The incus client wants a writable config dir, DynamicUser gives each connection its own /tmp.
        Environment = [ "INCUS_CONF=/tmp/incus" ];
      };
    };

    # Incus maps rbd volumes through the kernel client.
    boot.kernelModules = lib.mkIf onCeph [ "rbd" ];

    # The default qemu has no ceph support, so VMs with an ISO or disk on ceph won't boot. qemu_full has it.
    nixpkgs.overlays = lib.mkIf onCeph [ (final: _: { qemu_kvm = final.qemu_full; }) ];

    # Hosts never talk to or route for instance networks, so instances can't reach mgmt or ceph.
    networking.nftables.tables.instance-isolation = {
      family = "inet";
      content = builtins.replaceStrings
        [ "@interfaces@" ]
        [ (nftSet instanceInterfaces) ]
        (builtins.readFile ./config/instance-isolation.nft);
    };

    # Instances share L2, so stop one from posing as the router to the others (rogue DHCP, RAs).
    # MAC and ARP spoofing are handled per NIC by incus, see security.mac_filtering in the profiles.
    networking.nftables.tables.instance-guard = lib.mkIf (bridges != [ ]) {
      family = "bridge";
      content = builtins.replaceStrings
        [ "@bridges@" "@fromInstance@" ]
        [ (nftSet bridges) (lib.optionalString (uplinks != [ ]) "iifname != ${nftSet uplinks} ") ]
        (builtins.readFile ./config/instance-guard.nft);
    };

    # The incus module loads br_netfilter, which sends bridged frames through the inet hooks as iifname/oifname
    # = the bridge, so the drops above would eat all instance traffic, DHCP included. Bridged stays L2 only.
    boot.kernel.sysctl = {
      "net.bridge.bridge-nf-call-iptables" = 0;
      "net.bridge.bridge-nf-call-ip6tables" = 0;
      "net.bridge.bridge-nf-call-arptables" = 0;
    };

    networking.firewall.interfaces = lib.genAttrs config.homelab.lan.adminInterfaces (_: {
      allowedTCPPorts = [ 8443 ];
    });
    users.users.admin.extraGroups = [ "incus-admin" ];
  };
}
