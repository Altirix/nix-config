# Turns off Kanidm's "Consent to Proceed" page for the clients given as arguments (server.nix). idm_admin's password
# is a file, $PASSWORD_FILE.
cache=$(mktemp -d -p "$RUNTIME_DIRECTORY")
trap 'rm -rf "$cache"' EXIT
KANIDM_TOKEN_CACHE_PATH=$cache/tokens
KANIDM_PASSWORD=$(< "$PASSWORD_FILE")
export KANIDM_TOKEN_CACHE_PATH KANIDM_PASSWORD

kanidm login
for client in "$@"; do
  kanidm system oauth2 disable-consent-prompt "$client"
done
