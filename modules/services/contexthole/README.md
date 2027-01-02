# contexthole

[ContextHole](https://github.com/Altirix/ContextHole) is a honeypot that keeps AI attack agents busy. Its own `docs/`
say what it does and have every option.

| Item | Trap | Dashboard |
|---|---|---|
| Host | `trap`, a rented server. It is in a private flake, not here (Private values). | `hosts/virtual/contexthole`, `10.100.4.10`, trap zone |
| Settings | `modules/decoy.nix` | `homelab.contexthole` (this directory) |
| Real SSH | Port 52022 | Port 22 |
| It connects to | Nothing, except its provider's DHCP server and clock | The trap's port 52022, and the router for its time |
| Logs and metrics to the monitoring VM | No | It sends none. The monitoring VM asks it for four numbers (Alerts). |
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

So the trap's host and the dashboard's values are in a private flake of their own, `contexthole-site`, in a private
repository that both admin devices clone. It takes everything else from this repository, and nothing here points to it.
`flake.nix`:

```nix
{
  inputs.nix-config.url = "github:Altirix/nix-config";

  outputs = { nix-config, ... }:
    let
      site = import ./site.nix;
    in
    {
      nixosConfigurations = {
        trap = nix-config.inputs.nixpkgs.lib.nixosSystem {
          specialArgs = { inputs = nix-config.inputs; nodes = nix-config.nixosConfigurations; };
          modules = [
            "${nix-config}/modules"
            "${nix-config}/modules/decoy.nix"
            ({ modulesPath, ... }: {
              imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

              nixpkgs.hostPlatform = "x86_64-linux";
              system.stateVersion = "26.11";
              networking.hostName = "chhp";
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
            })
          ];
        };

        contexthole = nix-config.nixosConfigurations.contexthole.extendModules {
          modules = [{
            homelab.contexthole.trap = { inherit (site) address hostKey; };
            sops.defaultSopsFile = ./secrets.yaml;
          }];
        };
      };
    };
}
```

`site.nix`:

```nix
{
  publicUrl = "http://tools.example.net";
  # One for each admin device, so that a lost one is taken out alone.
  adminKeys = [
    "ssh-ed25519 AAAA... admin" # desktop
    "ssh-ed25519 AAAA... admin" # laptop
  ];
  pullKeys = [ "ssh-ed25519 AAAA... pull" ];
  # Known after the install.
  address = null;
  hostKey = null;
}
```

`.sops.yaml`, with the two `admin_` lines of this repository's [.sops.yaml](../../../.sops.yaml). The VM's key follows
when it is installed (5. The dashboard):

```yaml
keys:
  - &admin_desktop age1...
  - &admin_laptop ssh-ed25519 AAAA...
creation_rules:
  - path_regex: secrets\.yaml$
    key_groups:
      - age:
        - *admin_desktop
        - *admin_laptop
```

Run `git add` for each new file, or Nix does not see it. Private keys never go in it, except encrypted with `sops`.

From then on, deploy `contexthole` from the private flake. `homelab-deploy` uses this repository, where the VM has no
values: it would stop the dashboard.

## Set up the dashboard

1. Give the trap zone its rules on the router:

   | From | To | Rule | Made by |
   |---|---|---|---|
   | home | `10.100.4.0/24`, TCP 22 | accept | there, `labs: home ssh, rdp` |
   | `10.100.4.0/24` | the router, UDP 123 | accept | there, `labs: time from the router` |
   | `10.100.0.11` | `10.100.4.10`, TCP 9100 | accept, for the alerts | `homelab-router apply` |
   | `10.100.4.0/24` | the trap's address, TCP 52022 | accept, when there is a trap | a patch in Altirix/Mikrotik |
   | `10.100.4.0/24` | everything else | drop | a patch in Altirix/Mikrotik |

   The last two go above `labs: logs in`. That rule and `labs: dls in` let every zone reach monitoring and dls.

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
- See the public address that the dashboard fetches the log from. That is the edge's (`ionos-de`), not the home's: labs
  goes out through its tunnel.
- Read the names in ContextHole's program. They lead to its public repository.
- On Oracle: read the server's metadata, ask Oracle's clock and DNS server at `169.254.169.254`, and list the names
  of the account's compartments. Oracle's firewall does not cover `169.254.0.0/16`. DNS questions can carry data out
  slowly.

Do not clean a server that was taken over. Terminate it with its boot volume, and make a new one with new keys.

## Set up the trap

The steps are for Oracle's free AMD server (`VM.Standard.E2.1.Micro`: a share of one core, 1 GB of memory). The
install, the update and the reboot ran on a test VM with 1 GB. Nobody has run them at Oracle yet. Another
provider works the same way if it has a firewall outside the server that can block outbound traffic. Ask the provider
first if it allows honeypots.

Oracle may take back an Always Free server that it finds idle: for 7 days, the processor and the network are each under
20% for the 95th percentile. A quiet trap is idle by that rule
([Always Free Resources](https://docs.oracle.com/en-us/iaas/Content/FreeTier/resourceref.htm)).

### 1. The keys and the host

The keys here are for the trap alone, use them nowhere else. They have no passphrase, because the installer and the
dashboard use them on their own. The admin keys get one after the install.

1. Make an admin key **on each admin device**, desktop and laptop. Each private key stays on its device. The comment
   can be read on the trap, so it names no device:

   ```sh
   ssh-keygen -t ed25519 -N "" -C admin -f ~/.ssh/trap
   cat ~/.ssh/trap.pub
   ```

2. Make the private flake on one of them (Private values), with both public keys in `adminKeys`.
3. Make the dashboard's key in its directory. It is only kept encrypted, for both devices. The last line prints the
   public key for `pullKeys`:

   ```sh
   ssh-keygen -q -t ed25519 -N "" -C pull -f /dev/shm/pull
   nix run nixpkgs#jq -- -n --rawfile key /dev/shm/pull '{"contexthole-pull-key": $key}' |
     sops encrypt --filename-override secrets.yaml --input-type json --output-type yaml --output secrets.yaml
   cat /dev/shm/pull.pub
   rm /dev/shm/pull /dev/shm/pull.pub
   ```

4. Commit it, make its private repository and push:

   ```sh
   gh api user/repos -f name=contexthole-site -F private=true --jq .ssh_url
   git remote add origin <that address>
   git push -u origin HEAD
   ```

5. Clone it on the other device, and check there that it can decrypt. This must print the key in `pullKeys`:

   ```sh
   sops decrypt --extract '["contexthole-pull-key"]' secrets.yaml | ssh-keygen -y -f /dev/stdin
   ```

Run the commands below from its directory, on either device. Pull before and push after, so that both have the same.

### 2. The server at Oracle

1. Use an account, or at least a compartment, with nothing else in it. Make no dynamic group and no policy for the
   server: without them it has no rights in the account.
2. Make a new VCN with one public subnet and no IPv6. Do not peer it with another network.
3. In the subnet's security list, let in only TCP 22 from your own address. Keep the outbound rule until the install is
   done. Use no network security group: Oracle adds its rules to those of the security list.
4. Make the instance: Ubuntu 24.04 Minimal, `VM.Standard.E2.1.Micro`, a public IPv4 address, the
   `~/.ssh/trap.pub` of the device you install from as its key, no initialization script.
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
2. Let in TCP 52022 from your own address and from the public address of `ionos-de`, which the dashboard's connection
   comes from. Remove TCP 22 from your own address.
   Away from home the laptop has another address, let that in for as long as you need it.
3. Put this in `~/.ssh/config` on both devices:

   ```
   Host trap
     HostName <address>
     Port 52022
     User admin
     IdentityFile ~/.ssh/trap
     IdentitiesOnly yes
     ForwardAgent no
   ```

4. Test Oracle's firewall alone. This takes the host's own firewall down until the reboot. `curl` must say
   that the connection timed out:

   ```sh
   ssh trap 'sudo nft delete table inet chhp-machine; curl -m 10 https://1.1.1.1; sudo reboot'
   ```

5. Check that the other device gets in too: `ssh trap true` there prints no error.
6. Put a passphrase on the admin key, on both devices. The key alone gives root on the trap:

   ```sh
   ssh-keygen -p -f ~/.ssh/trap
   ```

7. Only when `curl` timed out, let in TCP 22, 23, 80, 443, 5432 and 8080 from everywhere.

### 5. The dashboard

The trap also works without it, and keeps its log until the dashboard fetches it. Set the VM up first (Set up the
dashboard).

1. Read the trap's host key. Put it in `site.nix` with the address:

   ```sh
   ssh trap cat /etc/ssh/ssh_host_ed25519_key.pub
   ```

2. Read the VM's age key:

   ```sh
   ssh-keyscan -t ed25519 contexthole.labs.internal | nix run nixpkgs#ssh-to-age
   ```

   Add it to `.sops.yaml`, as `- &host_contexthole age1...` under `keys` and `- *host_contexthole` under `age`.
3. Encrypt the file for the VM too:

   ```sh
   sops updatekeys -y secrets.yaml
   ```

4. Deploy the VM:

   ```sh
   git add -A
   nixos-rebuild switch --flake .#contexthole --target-host admin@contexthole.labs.internal --sudo
   ```

## Alerts

They come to the phone through the lab's own monitoring and ntfy ([monitoring](../monitoring/README.md#alerts)). The
monitoring VM asks the dashboard's VM each minute, so that one still starts no connection and has no ntfy account.

| Alert | When |
|---|---|
| `HoneypotStopped` | ContextHole on the trap gives no sign of life for 5 minutes, but its server answers |
| `HoneypotUnreachable` | the log can't be fetched for 10 minutes |
| `HoneypotHostKeyChanged` | the server shows another SSH host key |
| `HoneypotLogTampered` | the trap's log lost events that the dashboard had copied |
| `HoneypotDashboardUnreachable` | the dashboard's VM gives no answer for 10 minutes. Quiet until it answered once. |

After a restart ContextHole reads its log first, which can take minutes on a small server. A restart after an update
can send `HoneypotStopped` when the log is large.

Only times and one flag leave the VM (`contexthole-status.timer`, port 9100), never text from the log. Whoever takes
over the trap can hide that it stopped, by sending signs of life of their own. The router needs one rule, which
`homelab-router apply` makes: `nix-config: labs: monitoring to contexthole`.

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
weekly lock update, or its kernel gets old. The deploy box builds the system and copies it over. Run this in the private
flake:

```sh
nix flake update nix-config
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

`sudo chhp token` on the VM prints the token.
