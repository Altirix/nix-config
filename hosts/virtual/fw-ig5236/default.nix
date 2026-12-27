# Agent sessions for the IG5236 firmware (modules/services/agent-host), steered from claude.ai. One VM per firmware
# project, so each has its own share of the hypervisor. Nothing unknown runs here: samples go to mcp-sandbox.
{ nodes, pkgs, ... }:

{
  system.stateVersion = "26.11";

  homelab.vm = {
    # A simulator run keeps one core busy.
    cpus = 8;
    memory = "32GiB";
    # A flashed drive image is 3 GB, a worktree with its build 1 GB.
    disk = "160GiB";
  };

  homelab.agentHost = {
    enable = true;
    repos.ig5236.repo = "Altirix/REA-IG5236";
    # GCC 9.3.1, fetched once into the clone by the repo's tools/match/fetch_toolchain.sh.
    sharedDirs = [ ".analysis/toolchains" ];
    sessionsMemory = "8G";
    # A boot takes 1 to 3 GB, a sustained write 9 to 13 GB.
    runs = {
      memory = "22G";
      shortReserve = "6G";
      longCores = 7;
    };
    packages = with pkgs; [
      gcc
      # With these the repo builds its faster unicorn (tools/core_emu/unicorn_patch/build.py).
      cmake
      gnupatch
      pkg-config
      # arm-none-eabi-as, -ld, -objcopy and -objdump: the repo links with these, not with GCC 9.3.1's own.
      pkgsCross.arm-embedded.buildPackages.binutils-unwrapped
      (python3.withPackages (p: [ p.unicorn p.capstone ]))
    ];
  };

  homelab.agentShare.client = {
    enable = true;
    server = "agent-store";
    inherit (nodes.agent-store.config.homelab.labs) address;
    projects = [ "ig5236" ];
  };
  homelab.agentHost.notes = ''
    Big generated files that other sessions can use (drive images, save points, long logs) go on the share:
      agent-share put <file or directory> [name]   and   agent-share list
    They are read-only there: copy an image before a run that writes to it. Load save points of ig5236 only.
  '';
}
