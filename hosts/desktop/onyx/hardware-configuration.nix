# Placeholder until the install. Replace it with the output of this, run on the installer:
#   nixos-generate-config --no-filesystems --show-hardware-config
# It adds the CPU's KVM module (kvm-amd or kvm-intel), which the Windows VM needs, and the microcode.
{
  nixpkgs.hostPlatform = "x86_64-linux";
  boot.initrd.availableKernelModules = [ "nvme" "xhci_pci" "ahci" "usbhid" "usb_storage" "sd_mod" ];
}
