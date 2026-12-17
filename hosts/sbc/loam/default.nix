{
  imports = [ ../../../modules/printer.nix ];

  system.stateVersion = "26.05";

  # Renamed from basidium. Its zpool was made under the hostId the flake derived from that name, ZFS refuses to import
  # it under another one.
  networking.hostId = "5b271bc7";

  # 5C Lite: everything this RK3582's OTP doesn't mark bad, instead of the vendor's 2x A76, no GPU.
  # ip-state 00 00 04: all cores, GPU and both decoders good, rkvenc1 bad.
  homelab.hardware.rock5c = {
    enable = true;
    unlocked = true;
    wifi = true;
  };

  homelab.klipper.printerConfig = ./printer.cfg;
}
