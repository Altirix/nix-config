# Fails while a print is running or paused: a switch can restart Klipper, which ends the print. Asks Klipper on its own
# socket ($KLIPPER_SOCKET), so it works without Moonraker. $1 is the action of switch-to-configuration.
case "$1" in
  switch | test) ;;
  *) exit 0 ;;
esac

# Klipper ends each message with 0x03, and drops a client that closes its side before the answer: so the sleep.
# No Klipper, no print.
request='{"id": 1, "method": "objects/query", "params": {"objects": {"webhooks": ["state"], "print_stats": ["state"]}}}'
reply=
if [ -S "$KLIPPER_SOCKET" ]; then
  read -r -d $'\x03' reply < <(
    { printf '%s\x03' "$request" && sleep 10; } | socat - "UNIX-CONNECT:$KLIPPER_SOCKET" 2> /dev/null
  ) || reply=
fi
# After an emergency stop, print_stats still says paused, but that print can't go on.
state=$(jq -r '.result.status | select(.webhooks.state == "ready") | .print_stats.state' <<< "$reply")

case "$state" in
  printing | paused)
    echo "The printer has a print that is $state, and a switch can end it. Wait for it or cancel it." >&2
    echo "To switch anyway, set NIXOS_NO_CHECK=1. To switch at the next boot, use 'boot'." >&2
    exit 1
    ;;
esac
