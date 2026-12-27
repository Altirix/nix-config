# Coding agents of any project (modules/services/agent-pool): claude.ai sessions work here through Switchboard, at
# agents.peacocks.me. Projects are added in its portal. Nothing unknown runs here: samples go to mcp-sandbox.
{ pkgs, ... }:

let
  # The two ARM compilers that IG5236's firmware is built with, byte for byte. Its tools/match/fetch_toolchain.sh fetches
  # them from GitHub, which sessions don't reach.
  armGcc = version: hash: pkgs.fetchzip {
    url = "https://github.com/xpack-dev-tools/arm-none-eabi-gcc-xpack/releases/download/v${version}/xpack-arm-none-eabi-gcc-${version}-linux-x64.tar.gz";
    inherit hash;
  };
  toolchains = pkgs.linkFarm "arm-toolchains" {
    "gcc-9.3.1" = armGcc "9.3.1-1.4" "sha256-z80B7fv1C1PQAJkg8dZEnEP9iHTXhgabawOS0l1NgJQ=";
    "gcc-13.2.1" = armGcc "13.2.1-1.1" "sha256-n0ED6Ykl//GMoF6w7ydvIET0sPETy2TrhpPHBNqCidQ=";
  };
in
{
  system.stateVersion = "26.11";

  homelab.vm = {
    # A simulator run keeps one core busy.
    cpus = 8;
    memory = "16GiB";
    # Each session has its own checkout with its build. A flashed drive image is 3 GB.
    disk = "250GiB";
    # Its sessions can start again.
    oomPriority = 200;
  };

  homelab.agentPool = {
    enable = true;
    sessions = {
      total = 4;
      memory = 1;
    };
    # A firmware boot takes 1 to 3 GB, a sustained write 9 to 13 GB: that one goes to the CI
    # runners, a long run gets at most 7 here.
    runs = {
      memory = 10;
      shortReserve = 3;
      longCores = 7;
    };
    packages = with pkgs; [
      gcc
      cmake
      gnupatch
      pkg-config
      nodejs
      # Firmware: arm-none-eabi-as, -ld, -objcopy and -objdump, and the simulators' Python.
      pkgsCross.arm-embedded.buildPackages.binutils-unwrapped
      (python3.withPackages (p: [ p.unicorn p.capstone p.keystone-engine p.pyelftools p.pytest ]))
    ];
    environment.ARM_TOOLCHAINS = "${toolchains}";
    instructions = ''
      ig5236: before the first build, mkdir -p .analysis && ln -sfn "$ARM_TOOLCHAINS" .analysis/toolchains
    '';
  };

  # Shared with the relay on mcp-data. The sessions can't read it.
  homelab.switchboard.gateway.secretsFile = ../../../secrets/switchboard-agent-1.yaml;
}
