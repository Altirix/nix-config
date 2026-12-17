# homelab-router, the deploy box's tool for the router (modules/wsl.nix, also `nix run .#homelab-router`): OpenTofu
# with the RouterOS provider, config/main.tf, and what the hosts' config asks of the router (desired.nix) as its
# variables. README.md has the how-to.
{ lib, writeShellApplication, writeText, opentofu, coreutils, curl, gnused, jq, openssh, sops, nodes }:
let
  settings = import ./settings.nix;
  desired = import ./desired.nix { inherit lib nodes settings; };
  tfvars = writeText "homelab.auto.tfvars.json" (builtins.toJSON desired.tfvars);
  redact = writeText "redact.sed" (lib.concatMapStrings (r: "s#(${r.before})${r.secret}#\\1REDACTED#g\n") settings.export.redact);
in
(writeShellApplication {
  name = "homelab-router";
  runtimeInputs = [ (opentofu.withPlugins (plugins: [ plugins.terraform-routeros_routeros ])) coreutils curl gnused jq openssh sops ];
  runtimeEnv = {
    ROUTER_ROOT = "${./config}";
    ROUTER_TFVARS = tfvars;
    ROUTER_SSH = settings.ssh;
    ROUTER_REDACT = redact;
    BACKUP_PLAIN = settings.export.files.plain;
    BACKUP_SECRET = settings.export.files.secret;
    SNAPSHOT_HOST = desired.snapshot.host or "";
    SNAPSHOT_FILE = desired.snapshot.file or "";
  };
  text = builtins.readFile ./scripts/homelab-router.sh;
}).overrideAttrs {
  passthru = { inherit tfvars; };
}
