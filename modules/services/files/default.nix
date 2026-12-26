{ config, lib, pkgs, ... }:

# One set of files, reached two ways (README.md): SMB from home, and the web through a front door, with two servers.
# `private` (dufs, everything, read and write) goes behind the front door's sign-in, `public` (dufs, the public folder,
# read only) goes to anyone. The public one can't see the rest: its root holds only that folder.
#
# Sections are further folders in the share, each with a group, a size limit and rules of its own. They are on SMB and
# nowhere else. A service that works in one (modules/services/firmware) declares its section itself.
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

  sectionDir = name: "${cfg.directory}/${name}";
  sectionDirs = map sectionDir (lib.attrNames cfg.sections);
  ids = lib.mapAttrsToList (_: s: s.id) cfg.sections;

  # Mode of a section's folder. setgid: what is made in it keeps the folder's group, which is what lets a service take
  # a file that came over SMB.
  modes = { write = "2770"; read = "2750"; none = "2770"; };

  limit = pkgs.writeShellApplication {
    name = "files-limit";
    runtimeInputs = [ pkgs.coreutils pkgs.e2fsprogs pkgs.findutils pkgs.gawk pkgs.linuxquota ];
    text = builtins.readFile ./scripts/limit.sh;
  };
  # The project ID of `private` and `public` together, below every section's.
  ownProject = 1;
  setUpSection = name: s: ''
    ${lib.getExe limit} ${cfg.directory} ${toString s.id} ${toString s.size} ${sectionDir name}
  '' + (if s.folders == { } then ''
    install -d -m 2770 -o ${owner} -g ${name} ${sectionDir name}
  '' else ''
    install -d -m 0751 -o root -g ${name} ${sectionDir name}
  '' + lib.concatStrings (lib.mapAttrsToList
    (folder: f: ''
      install -d -m ${modes.${f.smb}} -o ${f.owner} -g ${f.group} ${sectionDir name}/${folder}
    '')
    s.folders));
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
        or deleted through the share, and one more for each section.
      '';
    };
    size = mkOption {
      type = types.nullOr types.ints.positive;
      default = null;
      example = 80;
      description = ''
        The most that `private` and `public` hold together, in GiB. Null is no limit: they can then fill the volume, and
        the sections with it.
      '';
    };

    sections = mkOption {
      default = { };
      description = ''
        More folders in the share, by name. Only SMB shows them: never the web, never the public folder. With just an `id`
        and a `size` a section is one folder that everyone on SMB can write to. A limit needs ext4 with project quotas
        (README.md, Set up).
      '';
      example = lib.literalExpression "{ manuals = { id = 971; size = 20; }; }";
      type = types.attrsOf (types.submodule ({ name, ... }: {
        options = {
          id = mkOption {
            type = types.ints.between 900 999;
            description = ''
              Number of the section's group, and of its quota. The files carry it, so it never changes and is never used
              again. Take one that no other user or group here has.
            '';
          };
          size = mkOption {
            type = types.ints.positive;
            description = "The most that the section holds, in GiB. A full section does not fill the others.";
          };
          folders = mkOption {
            default = { };
            description = "Folders in the section, which nobody can rename or delete through the share. None: the section is one.";
            type = types.attrsOf (types.submodule {
              options = {
                smb = mkOption {
                  type = types.enum [ "write" "read" "none" ];
                  default = "write";
                  description = "What SMB may do. `none` does not show the folder.";
                };
                owner = mkOption {
                  type = types.str;
                  default = owner;
                  description = "User that owns the folder. A folder that SMB may only read needs another one than `files`.";
                };
                group = mkOption {
                  type = types.str;
                  default = name;
                  defaultText = lib.literalMD "the section's";
                  description = "Group of the folder. A folder that SMB may not see needs another one than the section's.";
                };
              };
            });
          };
          backup = mkOption {
            type = types.bool;
            default = true;
            description = "The section goes into the host's backup (homelab.backup).";
          };
        };
      }));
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
    assertions = [
      {
        assertion = !(cfg.sections ? private || cfg.sections ? public);
        message = "homelab.files.sections: `private` and `public` are the share's own folders.";
      }
      {
        assertion = lib.allUnique ids;
        message = "homelab.files.sections: two sections have the same id.";
      }
    ] ++ lib.concatLists (lib.mapAttrsToList
      (name: s: lib.mapAttrsToList
        (folder: f: {
          assertion = (f.smb == "write") == (f.owner == owner) && (f.smb == "none") == (f.group != name);
          message = "homelab.files.sections.${name}.folders.${folder}: `smb = \"${f.smb}\"` does not fit its owner and group.";
        })
        s.folders)
      cfg.sections);

    users.groups = { ${owner} = { }; } // lib.mapAttrs (_: s: { gid = s.id; members = [ owner ]; }) cfg.sections;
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
        '' + lib.optionalString (cfg.size != null) ''
          ${lib.getExe limit} ${cfg.directory} ${toString ownProject} ${toString cfg.size} ${privateDir} ${publicDir}
        '' + lib.concatStrings (lib.mapAttrsToList setUpSection cfg.sections);
      };

      files-private = dufs "Web server for all files"
        [ "--bind" "0.0.0.0" "--port" (toString cfg.privatePort) "--allow-all" cfg.directory ]
        {
          User = owner;
          Group = owner;
          ReadWritePaths = [ privateDir publicDir ];
          # `files` is in their groups, for SMB.
          InaccessiblePaths = sectionDirs;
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
          comment = "public: anyone can read it on the web";
          "read only" = "no";
          "guest ok" = "no";
          "valid users" = lib.concatStringsSep " " cfg.smb.users;
          "force user" = owner;
          "force group" = owner;
          # Readable by the public web server, which runs as a user of its own.
          # Changeable by a section's group: a service may take the file. In the other folders the group is `files`.
          "create mask" = "0664";
          "force create mode" = "0664";
          "directory mask" = "2775";
          "force directory mode" = "0775";
          # A section's inner folders.
          "hide unreadable" = "yes";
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

    homelab.backup.paths = [ privateDir publicDir ]
      ++ map sectionDir (lib.attrNames (lib.filterAttrs (_: s: s.backup) cfg.sections));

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
