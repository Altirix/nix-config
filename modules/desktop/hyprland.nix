{ config, lib, pkgs, ... }:

# Hyprland through UWSM, started from greetd's tuigreet. The user's Hyprland, hypridle and hyprlock config are the files
# in config/, linked into ~/.config/hypr on every boot and switch.
let
  cfg = config.homelab.desktop.hyprland;
  inherit (config.homelab.desktop) user;
  home = config.users.users.${user}.home;

  configFiles = [ "hyprland.conf" "hypridle.conf" "hyprlock.conf" ];
in
{
  options.homelab.desktop.hyprland.enable = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      Hyprland as the session of `homelab.desktop.user`, with a lock screen, idle lock and a bar. Its config is
      modules/desktop/config/, edits in ~/.config/hypr are replaced.
    '';
  };

  config = lib.mkIf cfg.enable {
    programs.hyprland = {
      enable = true;
      withUWSM = true;
    };
    programs.hyprlock.enable = true;
    services.hypridle.enable = true;

    # A text greeter that lists the Wayland sessions and remembers the last user and session.
    services.greetd = {
      enable = true;
      settings.default_session = {
        command = lib.concatStringsSep " " [
          (lib.getExe pkgs.tuigreet)
          "--time"
          "--remember"
          "--remember-session"
          "--sessions ${config.services.displayManager.sessionData.desktops}/share/wayland-sessions"
        ];
        user = "greeter";
      };
    };

    # File pickers for apps that don't use Hyprland's portal.
    xdg.portal.extraPortals = [ pkgs.xdg-desktop-portal-gtk ];

    # The polkit agent ships a user unit, hyprland.conf starts it.
    systemd.packages = [ pkgs.hyprpolkitagent ];

    environment.systemPackages = with pkgs; [
      kitty
      fuzzel
      waybar
      mako
      hyprpolkitagent
      brightnessctl
      grim
      slurp
      wl-clipboard
      pavucontrol
      networkmanagerapplet
    ];

    fonts.packages = with pkgs; [
      noto-fonts
      noto-fonts-color-emoji
      nerd-fonts.jetbrains-mono
    ];

    # `L+` replaces what is there, so a change in config/ takes on the next switch.
    systemd.tmpfiles.rules = [
      "d ${home}/.config 0755 ${user} users -"
      "d ${home}/.config/hypr 0755 ${user} users -"
    ] ++ map (file: "L+ ${home}/.config/hypr/${file} - - - - ${./config/${file}}") configFiles;
  };
}
