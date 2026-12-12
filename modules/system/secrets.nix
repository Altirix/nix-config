{ lib, ... }:

{
  options.homelab.secrets = {
    groupFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Sops secrets file shared by every host of a type (compute.nix, edge.nix ...).
        It matches a group in .sops.yaml. Null means no shared file.
      '';
    };
  };
}
