# Turns off Kanidm's "Consent to Proceed" page for the clients given as arguments (server.nix). idm_admin's password
# is a file, $PASSWORD_FILE.
# The client keeps its session below ~/.cache, which it makes, and the kanidm user's home can't be written to.
HOME=$(mktemp -d -p "$RUNTIME_DIRECTORY")
trap 'rm -rf "$HOME"' EXIT
KANIDM_PASSWORD=$(< "$PASSWORD_FILE")
export HOME KANIDM_PASSWORD

kanidm login
for client in "$@"; do
  kanidm system oauth2 disable-consent-prompt "$client"
done
