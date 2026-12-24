# A Switchboard sidecar: the display of one Playwright session (servers/playwright.nix). It runs in the session's
# private /tmp (sharedTmp), where the browser finds X's socket. Nothing listens on TCP or on an abstract socket.
#
#   playwright-display <websocket socket>
#
# Xvnc on :1 serves VNC on a unix socket beside the sidecar's, IceWM gives the windows title bars, and websockify
# turns the VNC socket into the WebSocket that the portal passes the owner's noVNC to. If one of them ends, the
# sidecar ends, and Switchboard starts it again at the next call.

socket=$1
rfb="$(dirname "$socket")/display.rfb"

Xvnc :1 -geometry 1920x1080 -depth 24 -nolisten tcp -nolisten local \
  -rfbport -1 -rfbunixpath "$rfb" -rfbunixmode 0600 -SecurityTypes None -AlwaysShared &

for _ in $(seq 100); do
  [ -S /tmp/.X11-unix/X1 ] && [ -S "$rfb" ] && break
  sleep 0.1
done

DISPLAY=:1 icewm &
websockify --unix-listen="$socket" --unix-listen-mode=0660 --unix-target="$rfb" &

wait -n
exit 1
