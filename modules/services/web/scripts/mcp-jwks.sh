# mcp-jwks <url> <file>: an issuer's signing keys (a JWK set) for agentgateway (agentgateway.nix). The file changes
# only when the keys do, whole. A failed fetch, or an answer without keys, keeps the last file.
url=$1
file=$2
tmp=$(mktemp "$file.XXXXXX")
trap 'rm -f "$tmp"' EXIT
if ! curl -fsS --max-time 30 "$url" | jq -S -e 'select((.keys | length) > 0)' > "$tmp"; then
  echo "mcp-jwks: no keys from $url, keeping $file" >&2
  # No keys at all yet: agentgateway can't start, say so.
  [ -s "$file" ]
  exit
fi
if ! cmp -s "$tmp" "$file"; then
  chmod 0644 "$tmp"
  mv "$tmp" "$file"
  echo "mcp-jwks: new keys from $url"
fi
