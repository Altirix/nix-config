#!/usr/bin/env bash
# Run by .github/workflows/checks.yml: which checks a pull request changes, as a JSON list. That is each check whose
# derivation is not the one it has where the branch left main: its own files, a module it imports or a package in it
# changed. The checks in .github/ci.json `quick` are left out, they always run. A base that does not evaluate has
# nothing to compare with, then it is every check.
set -euo pipefail

base_sha=$(git merge-base origin/main HEAD)

# The checks of the flake $1, as { name: derivation }.
derivations() {
  local quick
  quick=$(jq -r '.quick | map("\"\(.)\"") | join(" ")' .github/ci.json)
  nix eval --json "$1#checks.x86_64-linux" \
    --apply "checks: builtins.mapAttrs (_: c: c.drvPath) (removeAttrs checks [ $quick ])"
}

head=$(derivations .)
base=$(derivations "git+file://$PWD?shallow=1&rev=$base_sha") || base='{}'
jq -cn --argjson head "$head" --argjson base "$base" '[$head | to_entries[] | select(.value != $base[.key]) | .key]'
