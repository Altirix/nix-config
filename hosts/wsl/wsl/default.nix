# The NixOS-WSL distro, see hosts/README.md (Install a WSL distro).
{
  # No hardware-configuration.nix, WSL has no hardware to describe.
  nixpkgs.hostPlatform = "x86_64-linux";

  # C:\Users\User: its .ssh is ~/.ssh, its .gitconfig is included.
  homelab.wsl.windowsUser = "User";
  # C:\Users\User\Documents\git\nix-config, at ~/nix-config.
  homelab.wsl.checkout = "Documents/git/nix-config";

  # agent-config and delegate-mcp for Claude Code, on the gateway of the llm host (modules/system/agents/README.md).
  homelab.agents.enable = true;

  # Keep what the distro was first installed with, /etc/nixos/configuration.nix in the stock image has it.
  system.stateVersion = "26.05";
}
