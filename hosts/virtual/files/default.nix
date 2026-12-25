# The file share (modules/services/files): SMB from home, files.peacocks.me and share.peacocks.me through the edge.
{
  system.stateVersion = "26.05";

  homelab.vm = {
    cpus = 2;
    memory = "2GiB";
  };

  homelab.files = {
    enable = true;
    smb = {
      users = [ "altirix" ];
      # HomeNet and the admin tunnel (Altirix/Mikrotik), whose rules let them through.
      networks = [ "10.10.0.0/24" "10.91.0.0/24" ];
    };
  };
}
