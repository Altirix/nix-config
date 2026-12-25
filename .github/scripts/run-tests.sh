#!/usr/bin/env bash
# Run by .github/workflows/checks.yml: builds the checks in $CHECKS (a JSON list) one after another, so that each VM
# test has the runner to itself. A failed one does not stop the rest.
set -euo pipefail

mapfile -t names < <(jq -r '.[]' <<< "$CHECKS")
failed=()
for check in "${names[@]}"; do
  echo "::group::$check"
  result=passed
  nix build -L --no-link ".#checks.x86_64-linux.$check" || {
    result=FAILED
    failed+=("$check")
  }
  echo "::endgroup::"
  echo "$check: $result"
  echo "- $check: $result" >> "$GITHUB_STEP_SUMMARY"
done

if [ "${#failed[@]}" -gt 0 ]; then
  echo "::error::Failed: ${failed[*]}"
  exit 1
fi
