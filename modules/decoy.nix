{ config, inputs, lib, ... }:

# A ContextHole trap on a rented server of its own. It expects to be attacked and to be taken over one day, so it is on
# no tunnel, sends nothing to the lab, and holds no secret and no address of the lab. The lab fetches its log
# (services/contexthole).
#
# Two walls keep a taken-over trap from reaching anyone. The one here holds until somebody is root. The provider's
# firewall holds after that too, and it is set up by hand: services/contexthole/README.md.
let
  cfg = config.homelab.decoy;
  sshPort = 52022;
  sendUser = "chhp-send";
  uid = name: toString config.ids.uids.${name};
  isAddress = server: builtins.match "[0-9.]+|[0-9a-fA-F:]+" server != null;
  sharedKeys = lib.concatMap (file: lib.splitString "\n" (builtins.readFile file))
    (lib.filter (lib.hasSuffix ".pub") (lib.filesystem.listFilesRecursive ./system/keys/admin));
  # Type and key, without the comment.
  bare = key: lib.concatStringsSep " " (lib.take 2 (lib.splitString " " key));
in
{
  imports = [ inputs.nix-packages.nixosModules.contexthole ];

  options.homelab.decoy.adminKeys = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = ''
      Public SSH keys of admin, made for this server and used nowhere else. The keys of the other hosts do not work
      here: they are public in this repo and would name its owner to whoever takes the server over.
    '';
  };

  config = {
    assertions = [
      {
        assertion = config.services.contexthole.send.keys != [ ];
        message = "decoy: set services.contexthole.send.keys to the dashboard's public key, or the dashboard runs on the trap";
      }
      {
        assertion = cfg.adminKeys != [ ];
        message = "decoy: set homelab.decoy.adminKeys, or nobody can log in";
      }
      {
        assertion = lib.intersectLists (map bare cfg.adminKeys) (map bare sharedKeys) == [ ];
        message = "decoy: homelab.decoy.adminKeys has a key of modules/system/keys/admin, make one for this server alone";
      }
      {
        assertion = lib.all isAddress config.networking.timeServers;
        message = "decoy: networking.timeServers must be IP addresses, the trap may not ask a DNS server";
      }
    ];

    services.contexthole = {
      enable = true;
      openFirewall = true;
      listen = lib.mkDefault [ ":80" ":8080" ];
      tls.listen = lib.mkDefault [ ":443" ];
      ssh.listen = lib.mkDefault [ ":22" ];
      telnet.listen = lib.mkDefault [ ":23" ];
      postgres.listen = lib.mkDefault [ ":5432" ];
    };

    # --- Nothing that names the lab or its owner ---
    # ContextHole's module calls what the server shows `chhp`, its own name leads to the source.
    homelab.monitoring.shipTo = null;
    # CI pushes what it builds to a public cache, and the system holds the trap's name.
    homelab.ci.build = false;
    # The revision would name this repo to whoever takes the server over.
    system.configurationRevision = lib.mkForce null;
    time.timeZone = "UTC";
    i18n.defaultLocale = "en_US.UTF-8";

    # --- The real SSH server ---
    users.users.admin.openssh.authorizedKeys = {
      keyFiles = lib.mkForce [ ];
      keys = cfg.adminKeys;
    };
    services.openssh = {
      # The trap has port 22, the real SSH server moves away.
      ports = [ sshPort ];
      allowSFTP = false;
      settings = {
        AllowUsers = [ "admin" sendUser ];
        # An admin's session must not lend a taken-over server a way out or a key.
        AllowAgentForwarding = false;
        AllowTcpForwarding = false;
        AllowStreamLocalForwarding = false;
        X11Forwarding = false;
        MaxAuthTries = 3;
      };
    };
    # Only wheel may even start sudo.
    security.sudo.execWheelOnly = true;

    # --- Network ---
    networking = {
      useNetworkd = true;
      useDHCP = lib.mkDefault true;
      # Oracle's clock, the same address on every one of its servers. Not DNS names: nothing here looks a name up.
      timeServers = lib.mkDefault [ "169.254.169.254" ];
      firewall = {
        enable = true;
        allowedTCPPorts = [ sshPort ];
        # Scans would fill the journal.
        logRefusedConnections = false;
      };
      nftables = {
        enable = true;
        # Root included, unlike ContextHole's own rule for its users. Answers to visitors pass as established. This
        # also closes the provider's metadata service, which gives out what it knows about the server and its account.
        tables.chhp-machine = {
          family = "inet";
          content = ''
            chain output {
              type filter hook output priority filter; policy drop;
              oifname "lo" accept
              ct state established,related accept
              icmpv6 type { nd-router-solicit, nd-neighbor-solicit, nd-neighbor-advert, mld2-listener-report } accept
              meta skuid ${uid "systemd-network"} udp sport 68 udp dport 67 accept
              meta skuid ${uid "systemd-network"} udp sport 546 udp dport 547 accept
              ${lib.concatMapStringsSep "\n    " (server:
                "meta skuid ${uid "systemd-timesync"} ${if lib.hasInfix ":" server then "ip6" else "ip"} daddr ${server} udp dport 123 accept")
                config.networking.timeServers}
            }
            chain forward {
              type filter hook forward priority filter; policy drop;
            }
          '';
        };
      };
    };
    services.resolved.enable = false;

    # --- Updates ---
    # The server downloads nothing. A deploy box builds the system and copies it over as admin.
    nix = {
      settings = {
        substituters = lib.mkForce [ ];
        trusted-users = lib.mkForce [ "root" "admin" ];
        allowed-users = [ "root" "admin" ];
      };
      channel.enable = false;
    };
    nixpkgs.flake = { setNixPath = false; setFlakeRegistry = false; };

    # --- Kernel ---
    # For somebody who runs code as the trap's user and looks for a way to root.
    security = {
      # A deploy that needs a new module works after a reboot.
      lockKernelModules = true;
      protectKernelImage = true;
    };
    boot = {
      loader.systemd-boot.editor = false;
      tmp.cleanOnBoot = true;
      kernel.sysctl = {
        "kernel.dmesg_restrict" = 1;
        "kernel.kptr_restrict" = lib.mkForce 2;
        "kernel.unprivileged_bpf_disabled" = 1;
        "net.core.bpf_jit_harden" = 2;
        "kernel.perf_event_paranoid" = 3;
        "kernel.yama.ptrace_scope" = lib.mkForce 2;
        "kernel.io_uring_disabled" = 2;
        "kernel.sysrq" = 0;
        "fs.suid_dumpable" = 0;
        "net.ipv4.conf.all.accept_redirects" = 0;
        "net.ipv4.conf.default.accept_redirects" = 0;
        "net.ipv6.conf.all.accept_redirects" = 0;
        "net.ipv6.conf.default.accept_redirects" = 0;
        "net.ipv4.conf.all.send_redirects" = 0;
        "net.ipv4.conf.default.send_redirects" = 0;
      };
    };
    # It gives up when udev is still busy, and would leave the kernel open.
    systemd.services.disable-kernel-module-loading.serviceConfig = { Restart = "on-failure"; RestartSec = "10s"; };
    systemd.coredump.enable = false;

    # --- A small server: one slow core, 1 GB of memory, a slow disk ---
    # Memory: compressed swap first, the disk only when that is full. When both are, the trap goes first and SSH stays.
    zramSwap = { enable = true; priority = 100; };
    swapDevices = [{ device = "/var/lib/swapfile"; size = 2048; priority = 1; }];
    # The core: ContextHole's module puts SSH and the system before visitors.
    systemd.services.chhp.serviceConfig.OOMScoreAdjust = 500;
    boot.kernelModules = [ "nf_conntrack" ];
    boot.kernel.sysctl = {
      "vm.swappiness" = 100;
      "vm.page-cluster" = 0;
      # With 1 GB the kernel would follow few connections, and a scan that fills the table shuts SSH out too.
      "net.netfilter.nf_conntrack_max" = 65536;
      "net.netfilter.nf_conntrack_tcp_timeout_established" = 7200;
    };

    # --- Less to run, less to use for an attacker, and no full disk ---
    homelab.tools.enable = false;
    environment.defaultPackages = lib.mkForce [ ];
    documentation.enable = false;
    # Generations are built and switched to from the deploy box.
    system.disableInstallerTools = true;
    boot.loader.grub.configurationLimit = 5;
    boot.loader.systemd-boot.configurationLimit = 5;
    nix.settings.auto-optimise-store = lib.mkForce false;
    services.logrotate.enable = false;
    systemd.oomd.enable = false;
    services.journald.settings.Journal = { SystemMaxUse = "200M"; RuntimeMaxUse = "16M"; MaxRetentionSec = "30day"; };
  };
}
