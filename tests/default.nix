# Flake checks, `nix build .#checks.x86_64-linux.<name>`, run by .github/workflows/checks.yml. VM tests need KVM.
{ self, pkgs, chromebooks }:
let
  vmTest = test: pkgs.testers.runNixOSTest test;
in
{
  chromebook = import ./chromebook.nix { inherit pkgs; };
  chromebook-slots = vmTest ./chromebook-slots.nix;
  tomato = import ./tomato.nix { inherit self pkgs; cross = chromebooks.cross.colluvium; };
  mcp = vmTest (import ./mcp.nix self);
  rea = vmTest (import ./rea.nix self);
  cache = vmTest ./cache.nix;
  web = vmTest (import ./web.nix self);
  deploy = vmTest ./deploy.nix;
  backup = vmTest (import ./backup.nix self);
  balance = vmTest (import ./balance.nix self);
  router = import ./router.nix { inherit self pkgs; };
  policy = import ./policy.nix { inherit self pkgs; live = pkgs.lib.attrNames chromebooks.nixosConfigurations; };
  lint = import ./lint.nix { inherit self pkgs; mcpJson = self.packages.x86_64-linux.mcp-json; };
}
