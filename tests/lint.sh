cd "$src" || exit 1
export HOME="$TMPDIR"
deadnix --fail --no-lambda-pattern-names .
statix check .
find . -name '*.sh' -print0 | xargs -0 shellcheck
find . -name '*.sh' -print0 | xargs -0 shfmt --diff
find . -name '*.py' -print0 | xargs -0 ruff check --no-cache
actionlint .github/workflows/*.yml
zizmor --offline --no-progress .
# Relative links only, the build has no network.
find . -name '*.md' -print0 | xargs -0 lychee --offline --no-progress
bash tests/lint-secrets.sh
touch "$out"
