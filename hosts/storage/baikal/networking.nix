{
  homelab.lan = {
    interface = "FILL-IN";
    vlans = {
      mgmt = {
        id = 90;
        address = "10.90.0.20/24";
        gateway = "10.90.0.1";
        dns = [ "10.90.0.1" ];
        domain = "mgmt.internal";
      };
      labs-uplink.id = 100;
    };
  };
}
