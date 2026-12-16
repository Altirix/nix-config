# Gives the Windows disk back before NixOS hibernates: Windows boots next and writes to it, so nothing here may hold it.
# Exits non-zero to stop the hibernation. Runs as root from windows-release.service.
#
# Environment (modules/desktop/dual-boot.nix): WINDOWS_VM, WINDOWS_DEVICES, WINDOWS_MOUNTS.

fail() {
  echo "windows-release: $*" >&2
  exit 1
}

# The VM must be off, and not saved to disk: a saved VM resumes onto a disk Windows has changed.
if virsh -c qemu:///system dominfo "$WINDOWS_VM" > /dev/null 2>&1; then
  state=$(virsh -c qemu:///system domstate "$WINDOWS_VM")
  if [ "$state" != "shut off" ]; then
    fail "the VM $WINDOWS_VM is '$state', shut Windows down inside it first"
  fi
  if virsh -c qemu:///system dominfo "$WINDOWS_VM" | grep -Eq '^Managed save:[[:space:]]+yes'; then
    fail "the VM $WINDOWS_VM has a saved state, start it and shut Windows down inside it first"
  fi
fi

for mountpoint in $WINDOWS_MOUNTS; do
  if mountpoint -q "$mountpoint"; then
    umount "$mountpoint" || fail "$mountpoint is in use, close what uses it (fuser -vm $mountpoint)"
  fi
done

# Mounted somewhere else by hand.
for device in $WINDOWS_DEVICES; do
  if findmnt -rn --source "$device" > /dev/null; then
    fail "$device is still mounted: $(findmnt -rn -o TARGET --source "$device" | head -n 1)"
  fi
done
