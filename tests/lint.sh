cd "$src" || exit 1
deadnix --fail --no-lambda-pattern-names .
statix check .
find . -name '*.sh' -print0 | xargs -0 shellcheck
actionlint .github/workflows/*.yml
touch "$out"
