# The monitoring VM's Alertmanager sends its Watchdog alert to the heartbeat topic every 5 minutes. No heartbeat for
# $SILENCE means monitoring, the tunnel, the router or home is down: nothing else can tell the phone then. Tells it once,
# again every 6 hours while it lasts, and once more when heartbeats come back.
# Env: NTFY (this server, on loopback), SILENCE (e.g. 15m), CREDENTIALS_DIRECTORY (token), STATE_DIRECTORY
token=$(< "$CREDENTIALS_DIRECTORY/token")
silent=$STATE_DIRECTORY/silent

# ntfy may still be starting: a deploy or a new secret restarts it just before this runs.
ask() {
  curl -sSf --retry 10 --retry-connrefused --retry-delay 2 -H "Authorization: Bearer $token" "$@"
}

post() {
  ask "$@" "$NTFY/alerts" > /dev/null
}

heartbeats=$(ask "$NTFY/heartbeat/json?poll=1&since=$SILENCE" | wc -l)

if ((heartbeats > 0)); then
  if [[ -e $silent ]]; then
    post -H "Title: Monitoring is back" -H "Tags: white_check_mark" -d "Heartbeats from the monitoring VM arrive again."
    rm "$silent"
  fi
  exit 0
fi

if [[ ! -e $silent || -n $(find "$silent" -mmin +360) ]]; then
  post -H "Title: Monitoring is silent" -H "Priority: high" -H "Tags: rotating_light" \
    -d "No heartbeat from the monitoring VM for $SILENCE. Monitoring, the tunnel, the router or home is down: alerts can't get out."
  touch "$silent"
fi
