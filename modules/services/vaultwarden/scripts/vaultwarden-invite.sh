# Lets one email address make an account. Signups are closed, and Vaultwarden's own way to invite someone is its admin
# page, which is off. The invitation is used up when the account is made.
if [[ $# -ne 1 || ! $1 =~ ^[A-Za-z0-9._+-]+@[A-Za-z0-9.-]+$ ]]; then
  echo "usage: sudo vaultwarden-invite <email address>" >&2
  exit 64
fi
if [[ $EUID -ne 0 ]]; then
  echo "vaultwarden-invite: run it with sudo" >&2
  exit 1
fi

# Vaultwarden looks addresses up in lower case. As its own user, so the database's files keep their owner.
email=${1,,}
runuser -u vaultwarden -- sqlite3 -cmd ".timeout 10000" "$DATABASE" \
  "INSERT OR IGNORE INTO invitations (email) VALUES ('$email');"
echo "$email can now make an account."
