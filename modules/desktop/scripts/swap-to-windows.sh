# Starts Windows once, from NixOS: sets the firmware's BootNext to Windows' boot entry, then hibernates (or reboots).
# The next boot after Windows comes back to NixOS, resumed where it was.
#
#   swap-to-windows            hibernate if this host can, otherwise reboot
#   swap-to-windows --reboot   reboot, the NixOS session is not kept
#
# Environment (modules/desktop/dual-boot.nix): WINDOWS_BOOT_ENTRY, HIBERNATE.

mode=reboot
[ "$HIBERNATE" = "true" ] && mode=hibernate

case "${1:-}" in
  "") ;;
  --reboot) mode=reboot ;;
  *)
    echo "usage: swap-to-windows [--reboot]" >&2
    exit 2
    ;;
esac

# Before BootNext: when the disk can't be released, nothing has changed yet.
if [ "$mode" = hibernate ]; then
  sudo systemctl start windows-release.service
fi

# "Boot0001* Windows Boot Manager	HD(...)": the four hex digits of the first entry with the label.
entry=$(sudo efibootmgr | grep -E '^Boot[0-9A-Fa-f]{4}' | grep -F "$WINDOWS_BOOT_ENTRY" | head -n 1 | cut -c5-8)
if [ -z "$entry" ]; then
  echo "swap-to-windows: no firmware boot entry named '$WINDOWS_BOOT_ENTRY'" >&2
  exit 1
fi

sudo efibootmgr --quiet --bootnext "$entry"

if [ "$mode" = hibernate ]; then
  # logind starts it and returns. When windows-release fails at that point, its OnFailure unit clears BootNext.
  systemctl hibernate
else
  systemctl reboot
fi
