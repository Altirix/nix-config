# libvirt's qemu hook: refuses to start the Windows VM unless the disk is free and clean. libvirt passes the domain
# and the operation, a non-zero exit at "prepare" stops the start.
#
# Environment (modules/desktop/dual-boot.nix): WINDOWS_VM, WINDOWS_DEVICES.

domain="$1"
operation="$2"

[ "$domain" = "$WINDOWS_VM" ] || exit 0
[ "$operation" = "prepare" ] || exit 0

refuse() {
  echo "windows-vm-guard: $*" >&2
  exit 1
}

for device in $WINDOWS_DEVICES; do
  if findmnt -rn --source "$device" > /dev/null; then
    refuse "$device is mounted on this host, unmount it first"
  fi

  # Exit codes are ntfs-3g's (volume.h).
  rc=0
  ntfs-3g.probe --readwrite "$device" || rc=$?
  case "$rc" in
    0) ;;
    12) refuse "$device is not NTFS, BitLocker may be on (turn it off in Windows)" ;;
    14) refuse "$device: Windows is hibernated, boot it and shut it down fully" ;;
    15) refuse "$device was not shut down cleanly, Fast Startup may be on (modules/desktop/README.md)" ;;
    *) refuse "$device is not safe to use (ntfs-3g.probe exit $rc)" ;;
  esac
done
