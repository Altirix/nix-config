# Desktops (onyx, quartz, ruby): handoff

Three client machines on one base (modules/desktop.nix). onyx also has Windows on its own NVMe. Last update: 2026-12-16.

## State

| Item | Value |
|---|---|
| Host | `hosts/desktop/onyx`, the RTX 3080 PC. Client systems are named after stones and minerals, one for each letter (hosts/README.md, Names). The owner chose them after "-ite", "-ium", "-stone" and "-lith" lists: a shared suffix gave long or obscure names. |
| RAM | onyx 64 GB (`swapSize = "64G"`), quartz 32 GB, ruby 16 GB. Swap for hibernation is at least RAM. |
| quartz, ruby | Same base as onyx. quartz dual boots too. ruby is NixOS only: the owner said it is too slow for anti-cheat games, and a Windows VM of a bare-metal install needs a second drive. ruby has `homelab.desktop.laptop` and amdgpu, no `homelab.hardware.nvidia`. |
| Installed | None of the three. `storage.nix` has a placeholder disk id, `hardware-configuration.nix` is a placeholder. |
| Secrets | None yet. modules/desktop.nix sets `passwordSecret` only when `sops.defaultSopsFile` is defined, which the flake does when `hosts/desktop/<host>/secrets.yaml` exists. Checked with extendModules: then `/run/secrets-for-users/user-password`. |
| Windows partitions | Empty until Windows is installed. |

## Decisions

| Decision | Why |
|---|---|
| One `tomato-recovery` for all Tomato boards | The owner asked for it. Recovery has no host secrets and uses wired DHCP, so the board defaults are enough (no AX200 firmware). Installers stay per host and carry their board's recovery. |
| NixOS hibernates, Windows shuts down fully | The owner keeps the NixOS session. Windows always clean means NixOS can mount it and boot it in a VM. |
| The Windows VM boots the bare-metal install | The owner wants their own Windows from NixOS. The guards keep one user of the disk at a time. |
| No VM of NixOS from Windows | NixOS is usually hibernated. The existing `hosts/wsl/wsl` is the NixOS on Windows. |
| No shared local partition | Both OSes hibernate or hold it. Files go through git, Syncthing or the homelab. |
| Login user is `admin` with a sops password | The policy check allows `hashedPasswordFile` under `/run/secrets*` only for `homelab.desktop.user` on a desktop. |
| `homelab.unfree.allow` | `allowUnfreePredicate` takes one definition. NVIDIA and Steam both add names. Since December 2026 every module uses it, the policy check refuses a predicate of a module's own (the CI cache push leaves `lib.unfree` out). |
| LVM volume group `system` | The name `root` gives `/dev/root/...`, which clashes with the kernel's `/dev/root`. |
| Laptop with dual boot: `windows-release-suspend` | A failed release fails all of suspend-then-hibernate, so a shut lid with the VM running would leave the laptop awake. OnFailure suspends instead. swap-to-windows runs the release binary directly, so its refusal does not suspend. |
| `systemctl hibernate` returns at once | So `swap-to-windows` cannot clear BootNext on failure. `windows-release` has `OnFailure=windows-bootnext-clear`. |

## Tested in the cloud session

| Check | Result |
|---|---|
| `policy`, `lint` | Pass |
| Other 21 hosts | Same diskoScript, initrd, bootloader installer and kernel params as `main` |
| onyx with partitions and a password secret (extendModules) | Evaluates. Mounts get `ro` for C:, `/run/secrets-for-users/user-password` |
| Scripts | Build with shellcheck. `windows-vm-guard`: a clean NTFS image passes, a non-NTFS image is refused (exit 12), an image with a `HIBR` hiberfil.sys (written with `ntfscp`) is refused (exit 14), other domains and operations pass |
| Full system build | Everything builds except two downloads the session's network refuses: the NVIDIA .run (download.nvidia.com) and the Steam tarball (repo.steampowered.com). CI can reach both. |
| lanzaboote input | Locked through `git+https` in a scratch copy, then the node was rewritten to `github:` with the same rev and narHash. The prefetched narHashes of crane and rust-overlay match the lock. |

## Not tested

| Item | Why |
|---|---|
| Hibernation and resume, NVIDIA power management | Needs the hardware |
| Secure Boot key enrollment, Windows boot with the enrolled keys | Needs the hardware |
| `swap-to-nixos.ps1` | Needs Windows. The Linux Boot Manager label is from systemd-boot. Check it with `bcdedit /enum firmware` |
| The libvirt hook in libvirtd | Only the script was run, not libvirtd calling it |
| Hyprland config | Not started. Check binds, `kb_layout = gb` and the waybar default config |
