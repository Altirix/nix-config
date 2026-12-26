{ config, lib, pkgs, ... }:

# A share for big generated files between the agent VMs, over NFSv4. Every client reads all of it and writes only into
# the incoming directories of its projects. The keeper on the server takes files from there, read-only for everyone from then
# on, and removes old ones. Setting it up: README.md.
let
  cfg = config.homelab.agentShare;
  inherit (cfg) server client;
  inherit (lib) mkOption types;
  root = "/srv/share";
  addresses = lib.unique (lib.catAttrs "address" (lib.attrValues server.projects));
  # Ids of the server only, the clients never see them.
  incomingId = 1501;

  units = { G = 1024 * 1024 * 1024; M = 1024 * 1024; };
  bytes = size:
    let m = builtins.match "([0-9]+)([MG])" size; in lib.toInt (lib.head m) * units.${lib.last m};

  agentShare = pkgs.writeShellApplication {
    name = "agent-share";
    runtimeInputs = with pkgs; [ python3 git gnutar zstd ];
    text = ''
      export AGENT_SHARE_PROJECTS=${lib.escapeShellArg (lib.concatStringsSep " " client.projects)}
      exec python3 ${./scripts/agent-share.py} "$@"
    '';
  };

  # Units, not fileSystems: a test VM drops those of a module.
  mount = where: path: extra: {
    inherit where;
    # The address: a name may give an IPv6 one, which the server does not know.
    what = "${client.address}:${path}";
    type = "nfs";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    # soft: a server that is away gives an error after a while, not a hang. The caches are short, a new file shows up
    # within seconds.
    options = lib.concatStringsSep "," ([ "nfsvers=4.2" "soft" "timeo=50" "retrans=2" "actimeo=2" "lookupcache=positive" "nodev" "nosuid" "noexec" ] ++ extra);
    mountConfig.TimeoutSec = 30;
  };
in
{
  imports = [ ../../networking/dials.nix ];

  options.homelab.agentShare = {
    server = {
      enable = lib.mkEnableOption "the share for the agent VMs' generated files";
      projects = mkOption {
        type = types.attrsOf (types.submodule {
          options = {
            address = mkOption {
              type = types.str;
              description = "Address of the one VM that adds files for this project. Several projects can be on one VM.";
            };
            limit = mkOption {
              type = types.strMatching "[1-9][0-9]*[MG]";
              default = "100G";
              description = "Size of the project's files together. At the limit the least recently used ones go.";
            };
          };
        });
        default = { };
        example = { site = { address = "10.100.1.20"; limit = "50G"; }; };
        description = "Projects with a part of the share, by name. Each VM reads the parts of all.";
      };
      unusedDays = mkOption {
        type = types.ints.between 3 365;
        default = 30;
        description = "Days without a read after which a file is removed.";
      };
    };
    client = {
      enable = lib.mkEnableOption "the share at /mnt/share and the agent-share command";
      server = mkOption {
        type = types.str;
        description = "Host name of the server.";
      };
      address = mkOption {
        type = types.str;
        description = "Address of the server.";
      };
      projects = mkOption {
        type = types.nonEmptyListOf (types.strMatching "[a-z0-9-]+");
        example = [ "site" "docs" ];
        description = "Projects whose parts this VM adds files to. With several, each has the name of its clone.";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf server.enable {
      users.users.agent-store = { isSystemUser = true; group = "agent-store"; };
      users.groups.agent-store = { };
      # What clients write as, whoever they are there.
      users.users.agent-incoming = { isSystemUser = true; uid = incomingId; group = "agent-incoming"; };
      users.groups.agent-incoming.gid = incomingId;

      systemd.tmpfiles.rules = [
        "d ${root} 0755 root root -"
        "d ${root}/files 0755 root root -"
        "d ${root}/incoming 0755 root root -"
      ] ++ lib.concatMap
        (name: [
          "d ${root}/files/${name} 0755 agent-store agent-store -"
          # setgid: the keeper's group on what clients write, so it can read it.
          "d ${root}/incoming/${name} 2770 agent-incoming agent-store -"
        ])
        (lib.attrNames server.projects);

      services.nfs.server = {
        enable = true;
        exports = ''
          ${root}/files ${lib.concatMapStringsSep " " (a: "${a}(ro,all_squash,no_subtree_check)") addresses}
        '' + lib.concatStrings (lib.mapAttrsToList
          (name: p: ''
            ${root}/incoming/${name} ${p.address}(rw,all_squash,anonuid=${toString incomingId},anongid=${toString incomingId},no_subtree_check)
          '')
          server.projects);
      };
      # Version 4 alone needs one port and no rpcbind.
      services.nfs.settings.nfsd = { vers3 = false; vers4 = true; };

      # Each address is pinned to its VM by the hypervisors, so it says who asks.
      networking.nftables.enable = true;
      networking.firewall.extraInputRules = lib.mkIf (addresses != [ ])
        "ip saddr { ${lib.concatStringsSep ", " addresses} } tcp dport 2049 accept";

      systemd.services.agent-store = {
        description = "Keeper of the agents' share";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          User = "agent-store";
          Group = "agent-store";
          ExecStart = "${lib.getExe pkgs.python3} ${./scripts/keep.py} ${root} ${lib.escapeShellArg (builtins.toJSON {
            inherit (server) unusedDays;
            projects = lib.mapAttrs (_: p: bytes p.limit) server.projects;
          })}";
          Restart = "always";
          RestartSec = 10;
          ProtectSystem = "strict";
          ReadWritePaths = [ root ];
          ProtectHome = true;
          PrivateNetwork = true;
          NoNewPrivileges = true;
        };
      };
    })

    (lib.mkIf client.enable {
      environment.systemPackages = [ agentShare ];
      homelab.dials.${client.server} = [ 2049 ];
      # The mount helper.
      boot.supportedFilesystems.nfs = true;
      systemd.mounts = [
        (mount "/mnt/share/files" "${root}/files" [ "ro" ])
      ] ++ map (name: mount "/mnt/share/incoming/${name}" "${root}/incoming/${name}" [ ]) client.projects;
      # Mounted at first use, so the VM boots and works without the server.
      systemd.automounts = map (where: { inherit where; wantedBy = [ "multi-user.target" ]; })
        ([ "/mnt/share/files" ] ++ map (name: "/mnt/share/incoming/${name}") client.projects);
    })
  ];
}
