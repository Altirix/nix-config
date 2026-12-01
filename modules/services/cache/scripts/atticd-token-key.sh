# Writes attic's token signing key to $KEY_FILE once, an existing key is kept.
if [ -s "$KEY_FILE" ]; then
  exit 0
fi
key="$(openssl genrsa -traditional 4096 | base64 -w0)"
echo "ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64=$key" > "$KEY_FILE.tmp"
mv "$KEY_FILE.tmp" "$KEY_FILE"
