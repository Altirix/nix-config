# Takes the scope maps from Kanidm's clients that server.nix doesn't have. $SCOPE_GROUPS is a JSON file,
# {"<client>": ["<group>", ...]}. idm_admin's password is a file, $PASSWORD_FILE.
# The client keeps its session below ~/.cache, which it makes, and the kanidm user's home can't be written to.
HOME=$(mktemp -d -p "$RUNTIME_DIRECTORY")
trap 'rm -rf "$HOME"' EXIT
KANIDM_PASSWORD=$(< "$PASSWORD_FILE")
export HOME KANIDM_PASSWORD

kanidm login
clients=$(kanidm system oauth2 list -o json)

# Kanidm writes a map as `<group>@<domain>: {<scopes>}`. A client that isn't there fails the unit: its maps weren't read.
stale=$(jq -r --slurpfile want "$SCOPE_GROUPS" '
  (map({key: .name[0], value: [.oauth2_rs_scope_map[]? | capture("^(?<group>[^@: ]+)").group]}) | from_entries) as $have
  | $want[0] | to_entries[] | .key as $client
  | ($have[$client] // error("Kanidm has no client \($client)")) - .value
  | .[] | "\($client) \(.)"' <<< "$clients")

[ -n "$stale" ] || exit 0
while read -r client group; do
  echo "$client: $group may no longer sign in"
  kanidm system oauth2 delete-scope-map "$client" "$group"
done <<< "$stale"
