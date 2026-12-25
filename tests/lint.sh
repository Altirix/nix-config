cd "$src" || exit 1
export HOME="$TMPDIR"
nixpkgs-fmt --check .
deadnix --fail --no-lambda-pattern-names .
statix check .
find . -name '*.nix' -print0 | xargs -0 nixf-diagnose
find . -name '*.sh' -print0 | xargs -0 shellcheck
find . -name '*.sh' -print0 | xargs -0 shfmt --diff
find . -name '*.py' -print0 | xargs -0 ruff check --no-cache
actionlint .github/workflows/*.yml
zizmor --offline --no-progress .
# Relative links only, the build has no network.
find . -name '*.md' -print0 | xargs -0 lychee --offline --no-progress
bash tests/lint-secrets.sh
python3 tests/lint-secret-formats.py
for dir in modules/services/*/; do
  if [ ! -f "$dir/README.md" ]; then
    echo "$dir has no README.md"
    exit 1
  fi
done
# modules/services/mcp/mcp-json.nix.
for file in .mcp.json .mcp.web.json; do
  if ! diff -u "$file" "$mcpJson/$file"; then
    echo "$file is stale: nix build .#mcp-json && install -m 644 result/.mcp*.json ."
    exit 1
  fi
done
touch "$out"
