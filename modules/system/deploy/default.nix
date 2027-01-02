{ config, lib, ... }:

# How homelab-deploy (package.nix, run from the WSL box) reaches and checks a host. Host types fill these in from
# their own addresses (virtual.nix, compute.nix), so the tool's target list follows the flake. A host without a
# `host` is not deployed or reported by the tool: the live installers, wsl, and hosts whose address the flake doesn't
# know (set it in the host to include one).
let
  cfg = config.homelab.deploy;
  inherit (lib) mkOption types;
  # The deployment page's key, made once (modules/services/launchpad/README.md, Set up). No host trusts it before.
  pageKey = ./page.pub;
in
{
  options.homelab.deploy = {
    host = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "auth.labs.internal";
      description = "Name the deploy box reaches this host on over ssh, as admin. null: not deployed by homelab-deploy.";
    };

    buildOnTarget = mkOption {
      type = types.bool;
      default = false;
      description = "Build the closure on the host itself instead of on the deploy box and copying it over.";
    };

    alone = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Refuse to deploy this host in a run with other hosts, so each is checked by hand (`ceph -s`) before the next.
      '';
    };

    rollbackAfter = mkOption {
      type = types.ints.positive;
      default = 300;
      description = ''
        Seconds from the start of the switch until the host rolls itself back unless the deploy confirmed it. Must
        cover the switch itself and the deploy's checks (settleTimeout).
      '';
    };

    page = mkOption {
      type = types.bool;
      default = true;
      description = ''
        The deployment page (modules/services/launchpad) may deploy this host: its key opens `admin` here. Off for a
        host whose values are in another flake, which a deploy from this repository would take away.
      '';
    };

    hostKey = mkOption {
      type = types.nullOr (types.strMatching "ssh-ed25519 [A-Za-z0-9+/=]+");
      default = (lib.importJSON ./host-keys.json).${config.networking.hostName} or null;
      defaultText = lib.literalExpression "this host's entry in modules/system/deploy/host-keys.json";
      description = ''
        The host's public ssh key. homelab-deploy takes no other for it. null: the deploy box keeps the key that it
        meets first. `homelab-deploy host-keys` fills the file.
      '';
    };

    settleTimeout = mkOption {
      type = types.ints.positive;
      default = 120;
      description = "Seconds the deploy waits for systemd's job queue to empty after the switch before calling it failed.";
    };
  };

  config.users.users = lib.mkIf (cfg.page && cfg.host != null && builtins.pathExists pageKey) {
    admin.openssh.authorizedKeys.keys = [ "restrict ${lib.trim (builtins.readFile pageKey)}" ];
  };

  # The switch and the checks both happen inside rollbackAfter, a host that rolls back while the deploy is still
  # checking it would look like a failed deploy.
  config.assertions = [{
    assertion = cfg.rollbackAfter >= cfg.settleTimeout + 60;
    message = "homelab.deploy.rollbackAfter must leave at least 60 s beyond settleTimeout for the switch";
  }];
}
