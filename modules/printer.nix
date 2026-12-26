{ ... }:

# Printer SBCs add Klipper, Moonraker, Mainsail and Planar to the shared SBC defaults.
# Hosts select their board hardware and their printer.
{
  imports = [
    ./sbc.nix
    ./services/klipper
  ];

  homelab.klipper = {
    enable = true;
    calibrationRepo = "git@github.com:Altirix/klipper-config.git";
    trustedClients = [ "10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16" "fe80::/10" ];
    planar = {
      enable = true;
      printers = [
        { host = "silt"; name = "Voron V0.2"; }
        { host = "loam"; name = "Voron 2.4"; }
        { host = "talus"; name = "VIRTU E3"; }
      ];
    };
  };
}
