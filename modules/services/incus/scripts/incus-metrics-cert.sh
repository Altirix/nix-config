# Makes this member's metrics client certificate once, on the host. The bootstrap trusts it as type metrics: it
# reads /1.0/metrics and nothing else. Lost, a new one is made and trusted at the next start.
# Env: DIR, NAME
[[ -s $DIR/key.pem && -s $DIR/cert.pem ]] && exit 0

umask 077
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -sha384 -nodes -days 36500 \
  -subj "/CN=$NAME" -keyout "$DIR/key.pem.new" -out "$DIR/cert.pem.new"
mv "$DIR/key.pem.new" "$DIR/key.pem"
mv "$DIR/cert.pem.new" "$DIR/cert.pem"
