{ config, lib, pkgs, ... }:

# One set of files, reached two ways (README.md): SMB from home, and the web through a front door, with two servers.
# `private` (dufs, everything, read and write) goes behind the front door's sign-in, `public` (dufs, the public folder,
# read only) goes to anyone. The public one can't see the rest: its root holds only that folder.
let
  cfg = config.homelab.files;
  inherit (lib) mkOption types;

  privateDir = "${cfg.directory}/private";
  publicDir = "${cfg.directory}/public";
  # Owns every file, whichever way it came in, so each way can change what another one wrote.
  owner = "files";

  # What both web servers share. dufs streams uploads to disk and resumes them.
  dufs = description: args: extra: {
    inherit description;
    wantedBy = [ "multi-user.target" ];
    requires = [ "files-dirs.service" ];
    after = [ "files-dirs.service" "network.target" ];
    unitConfig.RequiresMountsFor = [ cfg.directory ];
    serviceConfig = lib.recursiveUpdate
      {
        ExecStart = "${lib.getExe pkgs.dufs} ${lib.escapeShellArgs args}";
        Restart = "on-failure";
        UMask = "0022";
        CapabilityBoundingSet = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        # They answer, they never dial.
        IPAddressDeny = "any";
        IPAddressAllow = cfg.trustedProxies;
        # Netlink: dufs lists the interfaces when it starts.
        RestrictAddressFamilies = [ "AF_INET" "AF_NETLINK" ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" "~@privileged" "~@resources" ];
      }
      extra;
  };

  set = lib.concatStringsSep ", ";
in
{
  imports = [ ../web/publish.nix ../backup ];

  options.homelab.files = {
    enable = lib.mkEnableOption "the file share";

    directory = mkOption {
      type = types.path;
      default = "/srv/files";
      description = ''
        Where the files are, a volume of its own. It holds the folders `private` and `public`, which cannot be renamed
        or deleted through the share.
      '';
    };
    trustedProxies = mkOption {
      type = types.listOf types.str;
      default = config.homelab.publish.proxies;
      defaultText = lib.literalExpression "config.homelab.publish.proxies";
      description = ''
        Addresses of the front door. The firewall lets only them reach the web servers, which ask for no sign-in
        themselves.
      '';
    };
    privatePort = mkOption {
      type = types.port;
      default = 5000;
      description = "Port of the web server for all files, read and write. The front door must ask for sign-in.";
    };
    publicPort = mkOption {
      type = types.port;
      default = 5001;
      description = "Port of the web server for the public folder, read only.";
    };

    smb = {
      users = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = ''
          People who may sign in over SMB, to all files. Each has a password of its own, set on the host with
          `smbpasswd -a <name>` (README.md). Without one, SMB refuses the name.
        '';
      };
      networks = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "10.10.0.0/24" ];
        description = "Networks that reach SMB. The firewall and Samba both refuse all others.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.${owner} = { };
    users.users = {
      ${owner} = {
        isSystemUser = true;
        group = owner;
      };
      # Samba wants a Unix user behind each name. They can't log in, and own nothing.
    } // lib.genAttrs cfg.smb.users (_: {
      isSystemUser = true;
      group = owner;
    });

    systemd.services = {
      # Root's directory with the two folders in it: `files` owns the folders' contents and not their names, so nobody
      # moves the public folder away from under its server. Only once the volume is there, never on the root disk.
      files-dirs = {
        description = "Folders of the file share";
        unitConfig.RequiresMountsFor = [ cfg.directory ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          install -d -m 0755 -o root -g root ${cfg.directory}
          install -d -m 0700 -o ${owner} -g ${owner} ${privateDir}
          install -d -m 0755 -o ${owner} -g ${owner} ${publicDir}
        '';
      };

      files-private = dufs "Web server for all files"
        [ "--bind" "0.0.0.0" "--port" (toString cfg.privatePort) "--allow-all" cfg.directory ]
        {
          User = owner;
          Group = owner;
          ReadWritePaths = [ privateDir publicDir ];
        };

      files-public = dufs "Web server for the public folder"
        [ "--bind" "0.0.0.0" "--port" (toString cfg.publicPort) "/public" ]
        {
          DynamicUser = true;
          BindReadOnlyPaths = [ "${publicDir}:/public" ];
        } // {
        # A root of its own with only dufs and the public folder in it. (`TemporaryFileSystem = "/"` is ignored by
        # systemd, it hides nothing.)
        confinement = {
          enable = true;
          binSh = null;
          mode = "chroot-only";
        };
      };

      samba-smbd = {
        requires = [ "files-dirs.service" ];
        after = [ "files-dirs.service" ];
        unitConfig.RequiresMountsFor = [ cfg.directory ];
      };
    };

    services.samba = {
      enable = true;
      # Names come from DNS, not from NetBIOS or a Windows domain.
      nmbd.enable = false;
      winbindd.enable = false;
      settings = {
        global = {
          "server role" = "standalone server";
          "server string" = "files";
          "smb ports" = 445;
          "disable netbios" = "yes";
          "server min protocol" = "SMB3";
          # Signed always, encrypted with every client that can (Windows, macOS, Linux with `seal`).
          "server signing" = "mandatory";
          "smb encrypt" = "desired";
          "map to guest" = "never";
          "restrict anonymous" = 2;
          "hosts allow" = lib.concatStringsSep " " cfg.smb.networks;
          "load printers" = "no";
          "disable spoolss" = "yes";
          "printcap name" = "/dev/null";
        };
        files = {
          path = cfg.directory;
          comment = "private, and public: anyone can read it on the web";
          "read only" = "no";
          "guest ok" = "no";
          "valid users" = lib.concatStringsSep " " cfg.smb.users;
          "force user" = owner;
          "force group" = owner;
          # Readable by the public web server, which runs as a user of its own.
          "create mask" = "0644";
          "force create mode" = "0644";
          "directory mask" = "0755";
          "force directory mode" = "0755";
          # Windows' own marks as an attribute, not as the executable bits.
          "map archive" = "no";
          "store dos attributes" = "yes";
        };
      };
    };

    homelab.publish = {
      # The front door's site adds the sign-in. The public server is a site of its own there, by its port.
      upstream.port = cfg.privatePort;
      maxBodySize = "0";
    };

    homelab.backup.paths = [ privateDir publicDir ];

    # None of these ports is open to everyone on labs: the web servers trust whoever reaches them.
    networking.nftables.enable = true;
    networking.firewall.extraInputRules =
      lib.optionalString (cfg.trustedProxies != [ ]) ''
        ip saddr { ${set cfg.trustedProxies} } tcp dport { ${toString cfg.privatePort}, ${toString cfg.publicPort} } accept
      '' + lib.optionalString (cfg.smb.networks != [ ]) ''
        ip saddr { ${set cfg.smb.networks} } tcp dport 445 accept
      '';
  };
}
