# Makes Grafana's secret key once, on the host. Grafana signs sessions and encrypts the secrets in its database with
# it. Nothing in this repo gives Grafana a secret, so a lost key only signs everyone out.
# Env: KEY_FILE
[[ -s $KEY_FILE ]] && exit 0

umask 077
head -c 32 /dev/urandom | od -An -vtx1 | tr -d ' \n' > "$KEY_FILE.new"
mv "$KEY_FILE.new" "$KEY_FILE"
