{ config, inputs, ... }:

# FastAPI-DLS, licenses the vGPU guests over labs (through the router, `labs: dls in`). A guest sets
# homelab.vgpu.license.server to listen.ip and license.rootCa to a copy of /var/lib/fastapi-dls/cert/my_root_certificate.pem.
{
  imports = [
    # Without its flake's `self` the module builds fastapi-dls from this host's pkgs, so the nixpkgs.config below
    # applies to it (nixosModules.default uses the input's packages, built with nixpkgs' default config).
    (import "${inputs.fastapi-dls-nixos}/default.nix" { })
  ];

  system.stateVersion = "26.05";

  # It used under 700 MiB, its page cache aside.
  homelab.vm.memory = "2GiB";

  services.fastapi-dls = {
    enable = true;
    # Also written into client tokens as the address guests license against, so never 0.0.0.0.
    listen.ip = config.homelab.labs.address;
    lease.expire = 90;
  };

  # Its package asks for python312Packages by name. NixOS 26.11 has no binaries for that set, so the deploy box would
  # build some 190 packages, and on a WSL kernel watchfiles' tests fail. Python 3.13's are all on cache.nixos.org.
  nixpkgs.overlays = [ (final: _: { python312Packages = final.python313Packages; }) ];

  # fastapi-dls depends on python-jose, marked insecure for CVE-2026-120459. Pinned to the exact version, so a fixed
  # release isn't covered and this line can go once nixpkgs ships one. The service only listens on labs.
  nixpkgs.config.permittedInsecurePackages = [ "python3.13-python-jose-3.5.0" ];

  # Its root certificate, which every guest's license.rootCa is a copy of, and the leases. DynamicUser: the real
  # directory, /var/lib/fastapi-dls is a link to it.
  homelab.backup = {
    paths = [ "/var/lib/private/fastapi-dls" ];
    sqlite = [ "/var/lib/private/fastapi-dls/db.sqlite" ];
  };

  # Only on the labs bridge, the router decides who reaches it.
  networking.firewall.allowedTCPPorts = [ 443 ];
}
