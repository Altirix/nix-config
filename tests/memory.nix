self:
{ lib, pkgs, ... }:

# More memory for the VMs than the hypervisor has (modules/services/incus/README.md, Memory). `vm` has a VM's own
# give-back-cache and the balloon device as Incus makes it, and the test reads what its QEMU process holds. `host` has
# its OOM scores, set on stand-ins for QEMU (real VMs would need nested KVM), and runs out of memory.
let
  andromeda = self.nixosConfigurations.andromeda.config;
  balance = self.nixosConfigurations.balance.config;
  priority = andromeda.systemd.services.incus-oom-priority;
  osd = andromeda.systemd.services.ceph-osd-10.serviceConfig;

  # A process with QEMU's name, which takes as much memory as it is told, and holds it.
  qemu = pkgs.runCommandCC "qemu-stand-in" { } ''
    mkdir -p $out/bin
    $CC -x c -o $out/bin/qemu-system-x86_64 - << 'EOF'
    #include <stdlib.h>
    #include <unistd.h>
    int main(int argc, char **argv) {
      size_t size = strtoul(argv[1], 0, 10) << 20;
      volatile char *held = malloc(size);
      for (size_t i = 0; i < size; i += 4096) held[i] = 1;
      for (;;) pause();
    }
    EOF
  '';
in
{
  name = "memory";

  nodes.vm = {
    virtualisation = {
      memorySize = 2048;
      diskSize = 3072;
      qemu.options = [ "-device virtio-balloon-pci,free-page-reporting=on" ];
    };
    boot.kernelPackages = balance.boot.kernelPackages;
    systemd.services.give-back-cache.serviceConfig = { inherit (balance.systemd.services.give-back-cache.serviceConfig) Type ExecStart; };
    # A file in use.
    systemd.services.reader = {
      path = [ pkgs.coreutils ];
      script = "while :; do cat /root/hot > /dev/null; touch /run/read; sleep 1; done";
    };
  };

  nodes.host = {
    virtualisation.memorySize = 1024;
    # The test driver's machines panic instead.
    boot.kernel.sysctl."vm.panic_on_oom" = lib.mkForce 0;
    environment.systemPackages = [ qemu ];

    systemd.services.incus-oom-priority = {
      environment = {
        inherit (priority.environment) RUN_DIR;
        PRIORITIES = "ci=500 auth=-300 off=200 stale=200";
      };
      serviceConfig = { inherit (priority.serviceConfig) Type ExecStart LogLevelMax; };
    };
    # What an OSD's unit gets.
    systemd.services.osd = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        inherit (osd) OOMScoreAdjust;
        ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      };
    };
  };

  testScript = ''
    PRIORITIES = "${priority.environment.PRIORITIES}"
  '' + builtins.readFile ./memory.py;
}
