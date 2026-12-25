#!/usr/bin/env bash
# Run by .github/workflows/release.yml after a build of $INSTALLABLE (a check or a host's system): pushes what the
# build made to the attic cache (modules/services/cache). Without $ATTIC_TOKEN (forks, Dependabot, branches) it pushes nothing.
#
# Only the paths this job built: no signature (a path with one came from a cache, cache.nixos.org or the lab's where
# nix-packages' CI pushed it) and not a download. A download is the output of a fixed-output derivation (a source, a
# pnpm store): anyone can fetch it again, and many jobs share the big ones, so each job pushing them filled the cache
# host's link.
#
# The cache is public, so unfree packages stay out: every package whose name is in the flake's lib.unfree (what the
# systems allow, homelab.unfree.allow), its outputs and its download (src). The paths are pushed without their
# closure, so attic does not add the left-out ones back.
set -euo pipefail

if [ -z "${ATTIC_TOKEN:-}" ]; then
  echo "no ATTIC_TOKEN, nothing pushed"
  exit 0
fi

nix build --inputs-from . nixpkgs#attic-client --out-link "$RUNNER_TEMP/attic"
attic="$RUNNER_TEMP/attic/bin/attic"
"$attic" login lab "$ATTIC_SERVER" "$ATTIC_TOKEN"

drv="$(nix path-info --derivation "$INSTALLABLE")"
unfree="$(nix eval --json .#lib.unfree)"

# Store path names (hash-name) of the unfree packages' outputs and sources. Newer nix prints {"derivations": {...}}
# with bare names, older nix the derivations themselves with full paths: basename makes both the same. A derivation
# with __structuredAttrs keeps pname and src under structuredAttrs, not env.
nix derivation show --recursive "$drv" | jq -r --argjson unfree "$unfree" '
  (.derivations // .) | .[]
  | (.env + (.structuredAttrs // {})) as $a
  | select($a.pname as $p | $p != null and ($unfree | index($p)) != null)
  | ((.outputs[].path // empty), ($a.src // empty | strings))
  | split("/") | last
' | sort -u > "$RUNNER_TEMP/unfree-paths"

if [ -s "$RUNNER_TEMP/unfree-paths" ]; then
  echo "left out, unfree:"
  sed 's/^/  /' "$RUNNER_TEMP/unfree-paths"
fi

nix-store --query --requisites --include-outputs "$drv" | grep -v '\.drv$' \
  | { grep -vF -f <(sed 's|^|/nix/store/|' "$RUNNER_TEMP/unfree-paths") || true; } \
  | xargs --no-run-if-empty nix path-info --json \
  | jq -r '(if type == "array" then .[] else to_entries[] | .value + {path: .key} end)
      | select((.signatures // []) == [])
      | select(((.ca // "") | startswith("fixed:")) and .deriver != null | not) | .path' > "$RUNNER_TEMP/made-paths"

echo "$(wc -l < "$RUNNER_TEMP/made-paths") paths made by this job"
[ -s "$RUNNER_TEMP/made-paths" ] || exit 0
"$attic" push --stdin --no-closure "lab:$ATTIC_CACHE" < "$RUNNER_TEMP/made-paths"
