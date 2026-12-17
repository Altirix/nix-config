# Makes the watchdog's ntfy token once, on the host, and the line that gives it to ntfy. Lost, a new one is made at the
# next start: ntfy reads its tokens from the env file at each start.
# Env: DIR
[[ -s $DIR/token && -s $DIR/env ]] && exit 0

umask 077
token=$(ntfy token generate)
printf '%s' "$token" > "$DIR/token.new"
printf "NTFY_AUTH_TOKENS='watchdog:%s:watchdog'\n" "$token" > "$DIR/env.new"
mv "$DIR/token.new" "$DIR/token"
mv "$DIR/env.new" "$DIR/env"
