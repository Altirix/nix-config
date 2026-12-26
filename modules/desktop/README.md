# Desktop

Machines someone sits at, all on the same base (`modules/desktop.nix`): Hyprland, Secure Boot, one encrypted NVMe and
hibernation.

| Host | Hardware | RAM, swap | Extra |
|---|---|---|---|
| onyx | RTX 3080 | 64 GB, 64G | |
| quartz | RTX 4060 | 32 GB, 32G | |
| ruby | laptop, Ryzen 5 4600H, integrated Radeon | 16 GB, 16G | `homelab.desktop.laptop` |

onyx and quartz dual boot Windows from a second NVMe. ruby runs NixOS only.

With dual boot, NixOS hibernates and Windows always shuts down fully. Use Windows for games with kernel anti-cheat.
Use NixOS for everything else.

| Part | File | What it does |
|---|---|---|
| Host type | `modules/desktop.nix` | Turns on the parts below for `hosts/desktop/*` |
| Login and session | `default.nix`, `hyprland.nix` | User password from sops, Hyprland through UWSM, tuigreet, PipeWire, Steam |
| Hyprland config | `config/*.conf` | Linked into `~/.config/hypr` on each switch. Edit the files here, not there |
| Dual boot | `dual-boot.nix`, `scripts/` | `swap-to-windows`, Windows partitions on demand, the Windows VM and its guards |
| Windows side | `windows/swap-to-nixos.ps1` | Starts NixOS once and shuts Windows down |
| Secure Boot | `modules/system/secure-boot.nix` | lanzaboote. Anti-cheat on Windows needs Secure Boot on |
| Hibernation | `modules/system/hibernate.nix` | Hibernates to the swap volume. Units in `before` must pass first |
| GPU | `modules/hardware/nvidia.nix` | NVIDIA driver, open modules, video memory kept over hibernation |
| Disks | `modules/disks/disko.nix` | `boot.luks` and `boot.swapSize`: ESP, then LUKS, then LVM with swap and root |
| Laptop | `default.nix` | `laptop.enable`: power profiles, battery state, the lid suspends and hibernates after an hour |

## The rules

Only one OS uses the Windows disk at a time. The scripts enforce this.

| Rule | Enforced by |
|---|---|
| Before NixOS hibernates, the Windows VM is off and the Windows partitions are unmounted | `windows-release` service. If it fails, NixOS does not hibernate and BootNext is cleared |
| The Windows VM starts only on a clean disk that the host does not mount | `windows-vm-guard` libvirt hook |
| NixOS never mounts a hibernated or unclean Windows volume | ntfs-3g refuses it |
| Windows always shuts down fully | You: Fast Startup off, use `swap-to-nixos.ps1` |
| NixOS never shares a disk partition with Windows | Share files with git, Syncthing or the homelab instead |

## Install

`<host>` is onyx, quartz or ruby. Install Windows first, then NixOS. Without dual boot, skip step 1.

### 1. Windows (dual boot only)

1. Install Windows on its NVMe. Disconnect the NixOS NVMe during the install, so Windows puts its boot files only on its own disk.
2. In an administrator terminal, turn off Fast Startup and hibernation, and keep the clock in UTC:

   ```powershell
   reg add "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Power" /v HiberbootEnabled /t REG_DWORD /d 0 /f
   powercfg /h off
   reg add "HKLM\System\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /d 1 /t REG_DWORD /f
   ```

3. Turn off BitLocker (Settings, Privacy and security, Device encryption). The Windows VM has another TPM, and ntfs-3g cannot read BitLocker volumes.
4. Copy `windows/swap-to-nixos.ps1` to Windows. Make a shortcut that runs it as administrator.

### 2. Secrets for the host

Do this on the deploy box (WSL), before the install.

1. Make the host's ssh key. Its age key decrypts the host's secrets:

   ```sh
   mkdir -p /tmp/<host>/etc/ssh
   ssh-keygen -t ed25519 -N "" -C <host> -f /tmp/<host>/etc/ssh/ssh_host_ed25519_key
   ssh-to-age < /tmp/<host>/etc/ssh/ssh_host_ed25519_key.pub
   ```

2. Add the age key and a rule for `hosts/desktop/<host>/secrets.yaml` to `.sops.yaml`.
3. Make the password hash and put it in the secrets file as `user-password`:

   ```sh
   nix shell nixpkgs#mkpasswd -c mkpasswd -m yescrypt
   sops hosts/desktop/<host>/secrets.yaml
   ```

4. Write the LUKS password to a local file. You type the same password at each boot:

   ```sh
   read -rs -p "LUKS password: " pw && printf '%s' "$pw" > /tmp/disk.key && unset pw
   ```

### 3. NixOS

1. Connect both NVMe drives. Boot the NixOS installer ISO. Secure Boot must be off.
2. On the installer, find the NixOS drive's id and make the hardware config:

   ```sh
   ls -l /dev/disk/by-id/ | grep nvme
   nixos-generate-config --no-filesystems --show-hardware-config
   ```

3. Put the id in `hosts/desktop/<host>/storage.nix`. Replace `hardware-configuration.nix` with the output. Remove the arguments on its first line that it does not use, the lint check reports them. Check that `swapSize` is at least the size of RAM.
4. Set a root password on the installer (`sudo passwd root`), then install from the deploy box:

   ```sh
   nixos-anywhere --flake .#<host> --target-host root@<installer ip> \
     --disk-encryption-keys /tmp/disk.key /tmp/disk.key \
     --extra-files /tmp/<host>
   ```

5. Remove `/tmp/disk.key` and `/tmp/<host>` from the deploy box.

### 4. Secure Boot

The first boot makes the keys. The next boot enrolls them.

1. Boot NixOS once. `generate-sb-keys` makes the keys and `prepare-sb-auto-enroll` puts them on the ESP.
2. In the firmware setup, put Secure Boot in Setup Mode (the name can be "Reset to Setup Mode" or "Clear Secure Boot keys").
3. Reboot. systemd-boot enrolls the keys, with Microsoft's keys, so Windows and the GPU still start.
4. In the firmware setup, turn Secure Boot on.
5. Check in NixOS, then boot Windows once to check that it starts:

   ```sh
   sbctl status
   ```

### 5. Firmware settings for fast switches

| Setting | Value |
|---|---|
| Fast Boot | On |
| Memory Context Restore (AMD DDR5) | On. Without it, memory training adds 20 to 60 s to each boot |
| Boot logo | Off |
| Network boot (PXE), unused SATA, RAID | Off |
| Boot order | NixOS' "Linux Boot Manager" first |

## Laptop

`homelab.desktop.laptop.enable` (ruby) adds:

| Item | Behaviour |
|---|---|
| Lid shut, on battery | Suspend, then hibernate after 1 hour |
| Lid shut, on mains power | Lock only, so an external screen keeps working |
| Power profiles | `powerprofilesctl set power-saver`, `balanced` or `performance` |
| Brightness and volume keys | Bound in `config/hyprland.conf` |
| Lid shut while the Windows VM runs (a laptop with dual boot) | The disk can't be released, so it suspends only. Shut the VM down before you pack the laptop |

## Switch to Windows

```sh
swap-to-windows
```

Or press Super+Shift+W. The script releases the Windows disk, sets the firmware's BootNext to Windows, and hibernates.
The next boot after Windows resumes NixOS.

| Command | NixOS session |
|---|---|
| `swap-to-windows` | Kept (hibernate) |
| `swap-to-windows --reboot` | Not kept |

After a kernel or initrd change, reboot before you hibernate. A new kernel does not resume an image of the old one, so the session is lost.
`systemctl kexec` loads the new kernel without the firmware.

## Switch to NixOS

Run the `swap-to-nixos.ps1` shortcut in Windows. It sets the firmware's next boot to NixOS and shuts down.

If the script does not find the entry, list the entries and give the name:

```powershell
bcdedit /enum firmware
.\swap-to-nixos.ps1 -Label '<description of the NixOS entry>'
```

## Mount Windows and the Windows VM

Do this after Windows is installed.

1. Find Windows' NTFS partitions on NixOS:

   ```sh
   lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTUUID
   ```

2. Add them to the host. C: is read-only. A partition without `mountpoint` is only checked:

   ```nix
   homelab.desktop.dualBoot.windows.partitions = {
     system = { device = "/dev/disk/by-partuuid/<uuid>"; mountpoint = "/mnt/windows"; };
     recovery.device = "/dev/disk/by-partuuid/<uuid>";
   };
   ```

3. Switch, then open `/mnt/windows`. It mounts on first use and unmounts after 5 idle minutes.

The VM boots the same Windows install from its disk. In virt-manager, make a UEFI VM named `windows` with a TPM 2.0 and no new disk.
Then edit its XML. Add the whole Windows drive, and give Windows the board's SMBIOS so that activation stays:

```xml
<os>
  <smbios mode='host'/>
</os>
<disk type='block' device='disk'>
  <driver name='qemu' type='raw' cache='none' io='native'/>
  <source dev='/dev/disk/by-id/<windows nvme id>'/>
  <target dev='sda' bus='sata'/>
</disk>
```

Start on `bus='sata'`. Install the [virtio-win drivers](https://github.com/virtio-win/virtio-win-pkg-scripts) in Windows, then change to `bus='virtio'`.
The first VM boot is slow while Windows adds drivers. Games with kernel anti-cheat do not run in the VM.

Shut Windows down inside the VM before you use `swap-to-windows`. The host also shuts it down at its own shutdown.

## When something refuses

| Message | Cause | Fix |
|---|---|---|
| `the VM windows is 'running'` | The VM uses the disk | Shut Windows down inside the VM |
| `has a saved state` | A managed save of the VM | Start the VM, then shut Windows down inside it |
| `is in use` | A program has files open on the Windows mount | `fuser -vm /mnt/windows`, close it |
| `Windows is hibernated` | Windows hibernated, or `powercfg /h off` was undone | Boot Windows, shut down with `swap-to-nixos.ps1` |
| `was not shut down cleanly` | Fast Startup is on again, often after a feature update | Run the `reg add` for `HiberbootEnabled` again |
| `is not NTFS` | BitLocker is on | Turn off BitLocker in Windows |
| No password login | `secrets.yaml` is missing, so the user has no password | Step 2 of Install, then switch |
