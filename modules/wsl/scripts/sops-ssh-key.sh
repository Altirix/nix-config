# Prints the unlocked ~/.ssh/id_ed25519 for sops (SOPS_AGE_SSH_PRIVATE_KEY_CMD), asking for its passphrase once.
# sops itself asks each time, and it can't use the ssh agent. The unlocked copy is in /run, so in memory, and gone when
# WSL stops. sops sets SOPS_AGE_RECIPIENT to the recipient it tries: any other than this key exits 1 without asking,
# sops then goes on with its other keys.
key=$HOME/.ssh/id_ed25519
cache=/run/sops-ssh-key/id_ed25519

# Type and key, without the comment.
bare() { awk 'NR == 1 { print $1, $2 }'; }

[[ -r $key && -r $key.pub ]] || exit 1
public=$(bare < "$key.pub")
[[ $(bare <<< "${SOPS_AGE_RECIPIENT:-}") == "$public" ]] || exit 1

# Another key since the last time: its public key differs.
if [[ ! -f $cache || $(ssh-keygen -y -P "" -f "$cache" < /dev/null | bare) != "$public" ]]; then
  # ssh-keygen refuses a key file others can read, as Windows' drives show them. mktemp's is 0600.
  tmp=$(mktemp -p "${cache%/*}")
  trap 'rm -f "$tmp"' EXIT
  cat "$key" > "$tmp"
  for try in 1 2 3; do
    # Asks on the terminal, sops keeps stderr. A key without a passphrase doesn't ask.
    if ssh-keygen -q -p -N "" -f "$tmp" > /dev/null; then break; fi
    ((try < 3)) || exit 1
    echo "Wrong passphrase for $key, try again." > /dev/tty
  done
  mv "$tmp" "$cache"
fi
cat "$cache"
