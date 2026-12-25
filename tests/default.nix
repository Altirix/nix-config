# Flake checks, `nix build .#checks.x86_64-linux.<name>`, run by .github/workflows/release.yml (the
# quick ones in .github/ci.json also by checks.yml). VM tests need KVM.
{ self, pkgs, chromebooks }:
let
  vmTest = test: pkgs.testers.runNixOSTest test;
in
{
  chromebook = import ./chromebook.nix { inherit pkgs; };
  chromebook-slots = vmTest ./chromebook-slots.nix;
  tomato = import ./tomato.nix { inherit self pkgs; cross = chromebooks.cross.talus; };
  mcp = vmTest (import ./mcp.nix self);
  rea = vmTest (import ./rea.nix self);
  playwright = vmTest (import ./playwright.nix self);
  cache = vmTest ./cache.nix;
  web = vmTest (import ./web.nix self);
  home = vmTest (import ./home.nix self);
  deploy = vmTest ./deploy.nix;
  backup = vmTest (import ./backup.nix self);
  monitoring = vmTest (import ./monitoring.nix self);
  balance = vmTest (import ./balance.nix self);
  files = vmTest (import ./files.nix self);
  contexthole = vmTest (import ./contexthole.nix self);
  code = vmTest (import ./code.nix self);
  router = import ./router.nix { inherit self pkgs; };
  policy = import ./policy.nix { inherit self pkgs; live = pkgs.lib.attrNames chromebooks.nixosConfigurations; };
  lint = import ./lint.nix { inherit self pkgs; mcpJson = self.packages.x86_64-linux.mcp-json; };
}
