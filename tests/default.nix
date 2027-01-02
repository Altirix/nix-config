# Flake checks, `nix build .#checks.x86_64-linux.<name>`, run by .github/workflows/release.yml (the
# quick ones in .github/ci.json, and those a pull request changes, also by checks.yml). VM tests need KVM.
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
  sso = vmTest (import ./sso.nix self);
  immich = vmTest (import ./immich.nix self);
  home = vmTest (import ./home.nix self);
  deploy = vmTest ./deploy.nix;
  backup = vmTest (import ./backup.nix self);
  klipper = vmTest (import ./klipper.nix self);
  restore-paperless = vmTest (import ./restore.nix self "paperless");
  restore-kanidm = vmTest (import ./restore.nix self "kanidm");
  restore-balance = vmTest (import ./restore.nix self "balance");
  monitoring = vmTest (import ./monitoring.nix self);
  vulnerabilities = vmTest (import ./vulnerabilities.nix self);
  balance = vmTest (import ./balance.nix self);
  contexthole = vmTest (import ./contexthole.nix self);
  code = vmTest (import ./code.nix self);
  memory = vmTest (import ./memory.nix self);
  snapshots = vmTest (import ./snapshots.nix self);
  ci-control = pkgs.runCommand "ci-control-test" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    python3 ${./ci-control.py} ${../modules/services/ci-control/scripts/ci-control.py} > "$out"
  '';
  mcp-client = pkgs.runCommand "mcp-client-test" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    python3 ${./mcp-client.py} ${../modules/services/mcp/scripts/mcp-client.py} > "$out"
  '';
  ci-runner = vmTest ./ci-runner.nix;
  agent-pool = vmTest (import ./agent-pool.nix self);
  vaultwarden = vmTest (import ./vaultwarden.nix self);
  github-mirror = vmTest ./github-mirror.nix;
  storage = vmTest (import ./storage.nix self);
  router = import ./router.nix { inherit self pkgs; };
  policy = import ./policy.nix { inherit self pkgs; live = pkgs.lib.attrNames chromebooks.nixosConfigurations; };
  lint = import ./lint.nix { inherit self pkgs; mcpJson = self.packages.x86_64-linux.mcp-json; };
}
