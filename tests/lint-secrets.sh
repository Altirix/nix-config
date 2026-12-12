# Run by lint.sh from the flake's source. Fails on a secrets file sops wouldn't encrypt or that isn't encrypted,
# and on a private key in any file. Secrets files are the ones .sops.yaml has a rule for, plus secrets/*.yaml
# and hosts/*/*/secrets.yaml (the flake's defaultSopsFile), which must have a rule.
failed=0
fail() {
  echo "secrets: $*"
  failed=1
}

mapfile -t rules < <(sed -nE 's/^ *- path_regex: *//p' .sops.yaml)
mapfile -t files < <(find . -type f -not -path './.git/*' | sed 's#^\./##' | sort)

matches() {
  local rule
  for rule in "${rules[@]}"; do grep -qE "$rule" <<< "$1" && return 0; done
  return 1
}

for f in "${files[@]}"; do
  if matches "$f"; then
    if ! grep -q '^sops:' "$f" || ! grep -q 'ENC\[' "$f"; then fail "$f is not sops-encrypted"; fi
  elif [[ $f =~ ^secrets/.*\.yaml$ || $f =~ ^hosts/[^/]+/[^/]+/secrets\.yaml$ ]]; then
    fail "$f has no creation rule in .sops.yaml"
  fi
done

while IFS= read -r f; do fail "${f#./} holds a private key"; done < <(
  grep -rlE -e '-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY-----' -e 'AGE-SECRET-KEY-1[0-9A-Z]{58}' --exclude-dir=.git .
)

exit "$failed"
