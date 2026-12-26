# The file share (modules/services/files): SMB from home, files.peacocks.me and share.peacocks.me through the edge. Its
# section `firmware` (modules/services/firmware) is also at firmware.peacocks.me, with a key.
{
  system.stateVersion = "26.05";

  homelab.vm = {
    cpus = 2;
    memory = "3GiB";
  };

  homelab.files = {
    enable = true;
    # The volume has 200 GiB: this and each section's size fit in it together.
    size = 80;
    # More sections go here, `<name> = { id = <new number>; size = <GiB>; };` (modules/services/files/README.md).
    sections = { };
    smb = {
      users = [ "altirix" ];
      # HomeNet and the admin tunnel (Altirix/Mikrotik), whose rules let them through.
      networks = [ "10.10.0.0/24" "10.91.0.0/24" ];
    };
  };

  # 100 GiB, the module's own size.
  homelab.firmware.enable = true;
}
