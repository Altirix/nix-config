# agentgateway's config with each site's identity secret in place of its placeholder (agentgateway.nix), in the
# runtime folder, readable only by agentgateway's own user. The secrets come as systemd credentials identity-<site>.
# Usage: agentgateway-config <config> <site>...
set -eu
umask 077
config=$1
shift
out="$RUNTIME_DIRECTORY/agentgateway.yaml"
cp "$config" "$out.new"
for site in "$@"; do
  secret=$(cat "$CREDENTIALS_DIRECTORY/identity-$site")
  # Hex from openssl rand -hex 32. Anything else could break the YAML or the sed below.
  if [[ ! $secret =~ ^[A-Za-z0-9_-]{32,}$ ]]; then
    echo "agentgateway-config: the identity secret of $site is not 32 or more of A-Z, a-z, 0-9, _ and -" >&2
    exit 1
  fi
  sed -i "s|@identity-$site@|$secret|g" "$out.new"
done
mv "$out.new" "$out"
