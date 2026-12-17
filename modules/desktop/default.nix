{ config, lib, ... }:

# A desktop someone sits at: a local login with a password from sops, sound, NetworkManager, Steam. The session is
# hyprland.nix, Windows on its own disk is dual-boot.nix. modules/desktop.nix turns these on for hosts/desktop/.
let
  cfg = config.homelab.desktop;
in
{
  imports = [
    ./hyprland.nix
    ./dual-boot.nix
  ];

  options.homelab.desktop = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Make this host a desktop: local login for `user`, sound, NetworkManager.";
    };
    user = lib.mkOption {
      type = lib.types.str;
      default = "admin";
      description = ''
        The account that logs in at the screen. The policy check lets only this user have a password, and only from
        sops (`passwordSecret`).
      '';
    };
    passwordSecret = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Key in the host's secrets.yaml holding the user's password hash (`mkpasswd -m yescrypt`). Null: no password,
        the screen login and lock refuse the user, ssh with a key still works.
      '';
      example = "user-password";
    };
    laptop.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Power handling for a laptop: power profiles, battery state, and the lid suspends, then hibernates after an
        hour (only suspend without homelab.hibernate).
      '';
    };
    steam.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Install Steam with Proton. Games with kernel anti-cheat stay on Windows.";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      users.users.${cfg.user} = {
        isNormalUser = true;
        # Fixed, so file ownership on the Windows mounts (dual-boot.nix) is known at build time.
        uid = lib.mkDefault 1000;
        extraGroups = [ "wheel" "video" "networkmanager" ];
      };

      networking.networkmanager.enable = true;

      security.rtkit.enable = true;
      services.pipewire = {
        enable = true;
        alsa.enable = true;
        alsa.support32Bit = true;
        pulse.enable = true;
      };

      hardware.bluetooth.enable = true;
    }

    (lib.mkIf (cfg.passwordSecret != null) {
      # Decrypted before the users are made.
      sops.secrets.${cfg.passwordSecret}.neededForUsers = true;
      users.users.${cfg.user}.hashedPasswordFile = config.sops.secrets.${cfg.passwordSecret}.path;
    })

    (lib.mkIf cfg.laptop.enable {
      services.power-profiles-daemon.enable = true;
      services.upower.enable = true;
      services.logind.settings.Login = {
        HandleLidSwitch = if config.homelab.hibernate.enable then "suspend-then-hibernate" else "suspend";
        # On mains power with the lid shut, keep running (an external screen).
        HandleLidSwitchExternalPower = "lock";
      };
      systemd.sleep.settings.Sleep.HibernateDelaySec = "1h";
    })

    (lib.mkIf cfg.steam.enable {
      homelab.unfree.allow = [ "steam" "steam-unwrapped" ];
      programs.steam.enable = true;
    })
  ]);
}
