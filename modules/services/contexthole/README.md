# contexthole

[ContextHole](https://github.com/Altirix/ContextHole) is a honeypot that keeps AI attack agents busy. Its own `docs/`
say what it does and have every option.

| Item | Trap | Dashboard |
|---|---|---|
| Host | `hosts/decoy/trap`, a rented server. Not made until there is one. | `hosts/virtual/contexthole`, `10.100.4.10`, trap zone |
| Settings | `modules/decoy.nix` | `homelab.contexthole` (this directory) |
| Real SSH | Port 52022 | Port 22 |
| It connects to | Nothing | The trap's port 52022, and the router for its time |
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

The code of ContextHole is public, so the address is what an attacker needs to spot the trap. Both hosts have
`homelab.ci.build = false`: CI pushes what it builds to a public cache, and these systems hold the address.

Keep the values in a private repository, `Altirix/contexthole-site`, in `site.nix`:

```nix
{
  address = "203.0.113.7";
  hostKey = "ssh-ed25519 AAAA...";
  publicUrl = "http://tools.example.net";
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

## Set up the trap

1. Rent a server with its own public IPv4 address, at a provider that allows honeypots. Do not connect it to a tunnel.
2. Make `hosts/decoy/trap/default.nix`. Add `hardware-configuration.nix` and `storage.nix` from the server:

   ```nix
   { inputs, ... }:
   {
     system.stateVersion = "26.11";
     services.contexthole = {
       publicUrl = (import "${inputs.contexthole-site}/site.nix").publicUrl;
       send.keys = [ "ssh-ed25519 AAAA... contexthole-pull" ];
     };
   }
   ```

3. Make the key of the dashboard. The public half goes in `send.keys` above. The private half goes in the secrets of
   the dashboard as `contexthole-pull-key`. First add the VM's age key and a rule for the file to `.sops.yaml`
   ([README.md](../../../README.md#secrets)):

   ```sh
   ssh-keygen -t ed25519 -N "" -C contexthole-pull -f ./contexthole-pull
   sops hosts/virtual/contexthole/secrets.yaml
   ```

4. Install the server with `nixos-anywhere`, then read its host key and put it in `site.nix`:

   ```sh
   ssh -p 52022 admin@<address> cat /etc/ssh/ssh_host_ed25519_key.pub
   ```

5. Give the dashboard the values, in `hosts/virtual/contexthole/default.nix`:

   ```nix
   { inputs, ... }:
   {
     homelab.contexthole.trap = {
       inherit (import "${inputs.contexthole-site}/site.nix") address hostKey;
     };
   }
   ```

6. Deploy `contexthole`. `homelab-deploy` does not know the trap. Update it with `nixos-rebuild`:

   ```sh
   homelab-deploy switch contexthole
   NIX_SSHOPTS="-p 52022" nixos-rebuild switch --flake .#trap --target-host admin@<address> --sudo
   ```

The trap has the same admin keys as every host, and they are public in this repository. Whoever takes the server over
can match them to it.

## Look at it

The dashboard listens on loopback only. Open a tunnel, then `http://127.0.0.1:9090`:

```sh
ssh -L 9090:127.0.0.1:9090 admin@contexthole.labs.internal
```

`sudo contexthole token` on the VM prints the token.
