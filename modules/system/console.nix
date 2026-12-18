{ config, lib, ... }:

# Who gets a shell at a host's console: the Incus VM console, the IONOS panel, a screen and keyboard. Nobody logs in
# without a password, the boot loader can't be edited into a root shell, and a console shell left open closes itself.
# SSH stays key-only (system/ssh.nix): the password works at the console alone.
let
  cfg = config.homelab.console;
  shared = ../../secrets/console.yaml;
in
{
  options.homelab.console = {
    secretsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = if builtins.pathExists shared then shared else null;
      defaultText = lib.literalExpression "../../secrets/console.yaml, if it exists";
      description = ''
        Sops file with console-password, admin's password at the console (`mkpasswd -m yescrypt`), and, for a host
        that boots with grub, grub-password (`grub-mkpasswd-pbkdf2`). Null: admin has no password and nobody logs in
        at the console.
      '';
    };

    idleTimeout = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 600;
      description = "Seconds an idle shell on a console (tty, serial) stays open. 0: it never closes.";
    };
  };

  config = lib.mkMerge [
    {
      # init=/bin/sh on the kernel command line is a root shell with no password.
      boot.loader.systemd-boot.editor = lib.mkDefault false;

      # A console nobody logged out of stays open for the next person. ssh sessions and tmux panes are left alone.
      programs.bash.interactiveShellInit = lib.mkIf (cfg.idleTimeout > 0) ''
        case "$(tty 2>/dev/null)" in
          /dev/tty[0-9]* | /dev/ttyS[0-9]* | /dev/hvc[0-9]*) readonly TMOUT=${toString cfg.idleTimeout} ;;
        esac
      '';
    }

    (lib.mkIf (cfg.secretsFile != null) {
      sops.secrets.console-password = {
        sopsFile = cfg.secretsFile;
        neededForUsers = true;
      };
      users.users.admin.hashedPasswordFile = config.sops.secrets.console-password.path;
    })

    # Without a grub user, anyone at the console can edit an entry or open grub's shell. The default entry still boots
    # with no password (`--unrestricted`), older generations and edits ask for it.
    (lib.mkIf (cfg.secretsFile != null && config.boot.loader.grub.enable) {
      sops.secrets.grub-password.sopsFile = cfg.secretsFile;
      boot.loader.grub.users.admin.hashedPasswordFile = config.sops.secrets.grub-password.path;
    })
  ];
}
