{ config, inputs, lib, nodes, pkgs, ... }:

# NixOS-WSL distros: Windows owns the kernel, boot, disks and network, NixOS only the userland.
# The WSL distro is where deploys run from (README.md, Install and deploy) and takes Windows' identity: its
# hostname, its ssh agent, keys and config, and its git config.
let
  cfg = config.homelab.wsl;
  user = config.wsl.defaultUser;
  profile = "${config.wsl.wslConf.automount.root}/c/Users/${cfg.windowsUser}";
  sopsSshKey = pkgs.writeShellApplication {
    name = "sops-ssh-key";
    runtimeInputs = with pkgs; [ coreutils gawk openssh ];
    text = builtins.readFile ./wsl/scripts/sops-ssh-key.sh;
  };
in
{
  imports = [
    inputs.nixos-wsl.nixosModules.default
  ];

  options.homelab.wsl = {
    windowsUser = lib.mkOption {
      type = lib.types.str;
      description = "Windows account whose %USERPROFILE%\\.ssh and .gitconfig the default user takes.";
      example = "User";
    };
    checkout = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "This flake's checkout, relative to the Windows profile. Linked at ~/nix-config, `nix-config` changes into it.";
      example = "Documents/git/nix-config";
    };
    gitCredentialManager = lib.mkOption {
      type = lib.types.str;
      default = "${config.wsl.wslConf.automount.root}/c/Program Files/Git/mingw64/bin/git-credential-manager.exe";
      description = "Git for Windows' credential manager, for https remotes.";
    };
  };

  config = {
    wsl = {
      enable = true;
      # The shell `wsl -d <distro>` opens, passwordless sudo like every host (modules/default.nix).
      defaultUser = "admin";
      # Keys stay in Windows' OpenSSH agent, ssh in WSL asks it over interop (SSH_AUTH_SOCK).
      ssh-agent.enable = true;
      # ssh refuses a config or known_hosts others can write: Windows files on the drives are the default user's,
      # 0755, metadata keeps what Linux chmods.
      wslConf.automount.options = lib.concatStringsSep "," [
        "metadata"
        "uid=${toString config.users.users.${user}.uid}"
        "gid=${toString config.users.groups.users.gid}"
        "umask=022"
      ];
    };

    # No hostname of its own: wsl.conf leaves it out and WSL uses the Windows computer name. The flake output keeps
    # the directory name, so rebuild with `#<name>`.
    networking.hostName = lib.mkForce "";

    # One ~/.ssh for Windows and WSL: config and known_hosts, the keys' .pub pick them in the agent. `L` leaves an
    # existing ~/.ssh alone.
    systemd.tmpfiles.rules = [
      "L /home/${user}/.ssh - - - - ${profile}/.ssh"
      "d /run/sops-ssh-key 0700 ${user} users -"
    ] ++ lib.optional (cfg.checkout != null) "L /home/${user}/nix-config - - - - ${profile}/${cfg.checkout}";
    # sops asks for the ssh key's passphrase once, not for each file (wsl/scripts/sops-ssh-key.sh). A device whose key for
    # sops is another one never gets asked.
    environment.variables.SOPS_AGE_SSH_PRIVATE_KEY_CMD = lib.getExe sopsSshKey;
    environment.shellAliases = lib.mkIf (cfg.checkout != null) { nix-config = "cd ~/nix-config"; };

    # Windows' git config (name, email, aliases), then what has to differ in Linux: no CRLF checkouts for repos without
    # an eol in .gitattributes, Linux ssh (through the agent) and Git for Windows' credential manager in place of
    # Windows-only helpers.
    programs.git = {
      enable = true;
      config = [
        { include.path = "${profile}/.gitconfig"; }
        {
          core.autocrlf = "input";
          core.sshCommand = "ssh";
          # The empty helper drops the ones the Windows config set.
          credential.helper = [ "" cfg.gitCredentialManager ];
        }
      ];
    };

    # Deploys build here: KiCad, Ghidra and REA come from the lab's cache, which CI fills, not from hours of building
    # (modules/services/cache/README.md, Using it from a host, has what trusting its key means).
    nix.settings = {
      extra-substituters = [ "https://cache.peacocks.me/ci" ];
      extra-trusted-public-keys = [ "ci:0gozQ1SLHPvtLyVHm/a8CGaC/ea0fXuqUkGsnGj2wW4=" ];
    };

    # What deploying and installing the other hosts takes, nixos-rebuild comes with NixOS. homelab-deploy switches
    # and checks hosts (README.md, Install and deploy). openssl makes the secrets the READMEs generate (openssl rand).
    # gh sets the repos' CI secrets and variables and runs their workflows (modules/services/cache/README.md).
    # homelab-router puts the hosts' names and rules on the router (modules/networking/router/README.md).
    environment.systemPackages = with pkgs; [
      (callPackage ./system/deploy/package.nix { })
      (callPackage ./networking/router/package.nix { inherit nodes; })
      nixos-anywhere
      sops
      age
      openssl
      gh
    ];

    # WSL boots its own kernel, there is no bootloader to install.
    boot.loader.systemd-boot.enable = false;
    boot.loader.efi.canTouchEfiVariables = false;

    # Behind Windows' NAT, not on labs: the monitoring VM can't take its journal or metrics from there.
    homelab.monitoring.shipTo = null;

    # Only reachable from Windows itself, open nothing.
    networking.firewall.enable = true;
  };
}
