# Waits until the media directory is mounted, then gives it to Immich. The Incus agent mounts a share some time after
# the boot, and nothing in systemd says when.
media=$1 user=$2 group=$3

until mountpoint -q "$media"; do
  sleep 2
done
# Only the directory itself: what is in it is Immich's already.
chown "$user:$group" "$media"
chmod 0700 "$media"
