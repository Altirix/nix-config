# Static checks of the flake's own source: Nix formatting (nixpkgs-fmt), dead Nix code, statix lints (statix.toml),
# unused arguments and unknown names (nixf-diagnose), shellcheck and shfmt on every script (.shellcheckrc,
# .editorconfig), ruff on every Python file (ruff.toml), actionlint and zizmor on the workflows, links between the
# docs, a README.md in each modules/services/*, no plaintext secrets or private keys (lint-secrets.sh), secrets of the
# right length (secret-formats.toml), and an up-to-date .mcp.json and .mcp.web.json.
# deadnix leaves out unused names in `{ config, pkgs, ... }`, nixf-diagnose reports them.
{ self, pkgs, mcpJson }:
pkgs.runCommand "lint"
{
  src = self;
  inherit mcpJson;
  nativeBuildInputs = with pkgs; [ nixpkgs-fmt deadnix statix nixf-diagnose shellcheck shfmt ruff actionlint zizmor lychee cacert findutils gnugrep gnused diffutils python3 ];
}
  (builtins.readFile ./lint.sh)
