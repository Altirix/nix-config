# contexthole

[ContextHole](https://github.com/Altirix/ContextHole) is a honeypot that keeps AI attack agents busy. Its own `docs/`
say what it does and have every option.

| Item | Trap | Dashboard |
|---|---|---|
| Host | `hosts/decoy/trap`, a rented server. Not made until there is one. | `hosts/virtual/contexthole`, `10.100.4.10`, trap zone |
| Settings | `modules/decoy.nix` | `homelab.contexthole` (this directory) |
| Real SSH | Port 52022 | Port 22 |
| It connects to | Nothing, except its provider's DHCP server and clock | The trap's port 52022, and the router for its time |
| Logs and metrics to the monitoring VM | No | No |
| Built by CI | No | No. The VM test `tests/contexthole.nix` covers both. |

The dashboard copies the trap's log over SSH. The trap never connects to the lab, and it holds no address of the lab.
The package and the module come from [Altirix/nix-packages](https://github.com/Altirix/nix-packages).

## Private values

This repository is public. Never put these in it, in a pull request or in an issue:

| Value | Why |
|---|---|
| The trap's IP address and domain | An attacker who knows them stays away, or attacks on purpose |
| The trap's host key | It finds the address in public scan data |
| The public SSH keys that the trap accepts | Whoever takes the trap over reads them there, and a search finds this repository |

The code of ContextHole is public, so the address is what an attacker needs to spot the trap. Both hosts have
`homelab.ci.build = false`: CI pushes what it builds to a public cache, and these systems hold the address.

Keep the values in a private repository, `Altirix/contexthole-site`, in `site.nix`:

```nix
{
  address = "203.0.113.7";
  hostKey = "ssh-ed25519 AAAA...";
  publicUrl = "http://tools.example.net";
  adminKeys = [ "ssh-ed25519 AAAA... admin" ];
  pullKeys = [ "ssh-ed25519 AAAA... pull" ];
}
```

Then add the input to `flake.nix`. `flake.lock` holds a commit and a hash, not the values:

```nix
contexthole-site = {
  url = "git+ssh://git@github.com/Altirix/contexthole-site";
  flake = false;
};
```

From then on, `nix flake check` and the weekly lock update need an SSH key that can read that repository. In CI, that
is a read-only deploy key as an Actions secret, put in `~/.ssh` before Nix runs.

## Set up the dashboard

1. Add the trap zone to the router, in Altirix/Mikrotik. `homelab-router` does not write these rules.

   | From | To | Rule |
   |---|---|---|
   | home | `10.100.4.0/24`, TCP 22 | accept |
   | `10.100.4.0/24` | the router, UDP 123 | accept |
   | `10.100.4.0/24` | the trap's address, TCP 52022 | accept, when there is a trap |
   | `10.100.4.0/24` | everything else | drop |

2. Deploy the hypervisors, one for each run. Install the VM ([hosts/README.md](../../../hosts/README.md#add-a-vm)).
   Run `homelab-router apply` for its name.

Without `homelab.contexthole.trap.address` the VM is locked down and runs no dashboard.

## If somebody takes the trap over

`modules/decoy.nix` expects this. The VM test `contexthole` plays the host's part of it.

| Wall | Stops | Until |
|---|---|---|
| ContextHole's service has its own user, no privileges and a filter on system calls | Reading or changing the rest of the server | A hole in the kernel |
| The host's firewall lets nothing out, root included. Only answers, DHCP and the clock pass. | Attacks on others, downloads, a call home, the cloud's metadata | Somebody is root and removes it |
| No kernel modules after boot, no kexec, less of the kernel open to normal users | Ways to root, and hiding in the kernel | A hole in the kernel |
| Own admin key, no forwarding, no secret on it, nothing that names this repository | Steps to the lab or to other servers | Stays |
| The provider's firewall has no outbound rule | The same as the host's firewall | Stays. The server cannot change it. |

What somebody with root can still do:

- Read, change and delete the trap's log, and make up visits. The dashboard shows them as real.
- Send hostile text to the dashboard. It treats the log as hostile, and its machine reaches only the trap.
- Answer visitors as they like, from the trap's address. That includes malware or phishing on the open ports.
- Use the processor and the disk.
- See the public address that the dashboard fetches the log from. That is the lab's address.
- Read the names in ContextHole's program. They lead to its public repository.
- On Oracle: read the server's metadata, ask Oracle's clock and DNS server at `169.254.169.254`, and list the names
  of the account's compartments. Oracle's firewall does not cover `169.254.0.0/16`. DNS questions can carry data out
  slowly.

Do not clean a server that was taken over. Terminate it with its boot volume, and make a new one with new keys.

## Set up the trap

The steps are for Oracle's free AMD server (`VM.Standard.E2.1.Micro`: a share of one core, 1 GB of memory). The
install, the update and the reboot ran on a test VM with 1 GB. Nobody has run them at Oracle yet. Another provider works the same way if it has a firewall outside the server that can block outbound traffic. Ask the provider
first if it allows honeypots.

### 1. The keys and the host

Make two keys on the deploy box. Use them nowhere else:

```sh
ssh-keygen -t ed25519 -C admin -f ~/.ssh/trap
ssh-keygen -t ed25519 -N "" -C pull -f ./contexthole-pull
```

The public halves go in `site.nix`. The private half of `contexthole-pull` goes in the secrets of the dashboard as
`contexthole-pull-key`. First add the VM's age key and a rule for the file to `.sops.yaml`
([README.md](../../../README.md#secrets)):

```sh
sops hosts/virtual/contexthole/secrets.yaml
```

Make `hosts/decoy/trap/default.nix`:

```nix
{ inputs, modulesPath, ... }:
let
  site = import "${inputs.contexthole-site}/site.nix";
in
{
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  nixpkgs.hostPlatform = "x86_64-linux";
  system.stateVersion = "26.11";
  # Oracle's serial console.
  boot.kernelParams = [ "console=tty1" "console=ttyS0,115200" ];
  homelab.storage = {
    disks.root = "/dev/sda";
    # With `bios` it starts from BIOS and from UEFI.
    boot = { disks = [ "root" ]; bios = true; };
  };

  homelab.decoy.adminKeys = site.adminKeys;
  services.contexthole = {
    inherit (site) publicUrl;
    send.keys = site.pullKeys;
  };
}
```

Run `git add hosts/decoy/trap`, or Nix does not see it.

### 2. The server at Oracle

1. Use an account, or at least a compartment, with nothing else in it. Make no dynamic group and no policy for the
   server: without them it has no rights in the account.
2. Make a new VCN with one public subnet and no IPv6. Do not peer it with another network.
3. In the subnet's security list, let in only TCP 22 from your own address. Keep the outbound rule until the install is
   done. Use no network security group: Oracle adds its rules to those of the security list.
4. Make the instance: Ubuntu 24.04 Minimal, `VM.Standard.E2.1.Micro`, a public IPv4 address, `~/.ssh/trap.pub` as its key, no
   initialization script.
5. Under **Instance metadata service**, allow **Version 2 only**.
6. Check the disk. It must be `/dev/sda`, and the boot volume must be attached as paravirtualized. With iSCSI, the
   host's firewall can cut the server off from its own disk.

   ```sh
   ssh -i ~/.ssh/trap ubuntu@<address> lsblk
   ```

### 3. Install

This wipes the server's disk. The deploy box builds the system. The server downloads only the installer, about 370 MB.
The installer runs in memory, so both `--no-` options matter on 1 GB:

```sh
nixos-anywhere --flake .#trap --build-on local --no-disko-deps --no-substitute-on-destination \
  -i ~/.ssh/trap ubuntu@<address>
```

If it stops after the installer started, run it again from there:

```sh
nixos-anywhere --flake .#trap --build-on local --no-disko-deps --no-substitute-on-destination \
  --phases disko,install,reboot -i ~/.ssh/trap root@<address>
```

### 4. Close the way out, then open the trap

Do it in this order.

1. Delete **every** outbound rule of the security list.
2. Let in TCP 52022 from your own address and from the lab's. Remove TCP 22 from your own address.
3. Put this in `~/.ssh/config` on the deploy box:

   ```
   Host trap
     HostName <address>
     Port 52022
     User admin
     IdentityFile ~/.ssh/trap
     IdentitiesOnly yes
     ForwardAgent no
   ```

4. Test Oracle's firewall alone. This takes the host's own firewall down until the reboot. `curl` must fail:

   ```sh
   ssh trap 'sudo nft delete table inet decoy-machine; curl -m 10 https://1.1.1.1; sudo reboot'
   ```

5. Only when `curl` failed, let in TCP 22, 23, 80, 443, 5432 and 8080 from everywhere.

### 5. The dashboard

1. Read the trap's host key and put it in `site.nix`:

   ```sh
   ssh trap cat /etc/ssh/ssh_host_ed25519_key.pub
   ```

2. Give the dashboard the values, in `hosts/virtual/contexthole/default.nix`:

   ```nix
   { inputs, ... }:
   {
     homelab.contexthole.trap = {
       inherit (import "${inputs.contexthole-site}/site.nix") address hostKey;
     };
   }
   ```

3. Deploy it:

   ```sh
   homelab-deploy switch contexthole
   ```

## Memory on a 1 GB server

| State | Measured |
|---|---|
| The whole system, idle | About 250 MB used, 700 MB available |
| ContextHole, idle | 13 MB |
| ContextHole with 300 clients at once | 28 MB |
| ContextHole with 4,000 clients at once, close to its limit | 206 MB |

The client numbers come from a faster machine, not from a server with one slow core. There, the core is what runs out
first. The trap's service cannot take more than 512 MB. Compressed swap in memory comes next, then 2 GB of swap on the
disk. When all of that is full, the kernel stops the trap first and SSH stays.

## Update the trap

The trap downloads nothing, so it does not update itself. `homelab-deploy` does not know it. Update it after each
weekly lock update, or its kernel gets old. The deploy box builds the system and copies it over:

```sh
nixos-rebuild boot --flake .#trap --target-host trap --sudo
ssh trap sudo reboot
```

Use `boot` and a reboot, not `switch`: the running kernel takes no new modules. Do not add `--use-substitutes`, the
trap reaches no cache.

If you lock yourself out, Oracle's serial console shows the boot but gives no login: nobody has a password. Install
the server again.

## Look at it

The dashboard listens on loopback only. Open a tunnel, then `http://127.0.0.1:9090`:

```sh
ssh -L 9090:127.0.0.1:9090 admin@contexthole.labs.internal
```

`sudo contexthole token` on the VM prints the token.
