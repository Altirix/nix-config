{ config, lib, pkgs, ... }:

{
  options.homelab.tools.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Install the tools for work on a host: editor, git, network and disk tools.";
  };

  config = lib.mkIf config.homelab.tools.enable {
    environment.systemPackages = with pkgs; [
      vim
      git
      htop
      tmux
      curl
      dig
      smartmontools
      ssh-to-age
    ];
  };
}
