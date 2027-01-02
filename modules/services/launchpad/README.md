# Launchpad, the deployment page

`https://launchpad.peacocks.me`, on `hosts/virtual/launchpad`: what every host runs against `main`, and the buttons to change it.
The page and its NixOS module are [Altirix/launchpad](https://github.com/Altirix/launchpad), a flake input. Its README
says what it does. This directory has what the lab adds.

| Here | What |
|---|---|
| `default.nix` | The hosts' names, the page's key, ssh to the VMs for the router (`homelab.dials`), the front door, CI's cache |
| `homelab.deploy.page` ([modules/system/deploy](../../system/deploy)) | Whether the page may deploy a host: its key opens `admin` there |
| `modules/system/deploy/page.pub` | The page's public key. Until it is there, the VM runs nothing, no host trusts a key and the edge has no site. |

The page runs this repository's `homelab-deploy`. The page's tests check against that script when the VM's system is
built, so a change to the script that breaks the page fails there.

Two hosts are not deployed from the page, and it does not ask them what they run:

| Host | Why |
|---|---|
| `launchpad` | It would restart the page in the middle of its run. Deploy it from the WSL box, while no run is on. |
| `contexthole` | Its values are in a private flake. A deploy from this repository would stop the dashboard. |

The page and the WSL box can't deploy one host at the same time: `homelab-deploy` locks it for both. `nixos-rebuild` does
not look at the lock.

## What it can reach

It holds a key that opens `admin`, so root, on every host with `homelab.deploy.page`. That is why it has a VM and a zone
of its own.

| Wall | Stops |
|---|---|
| Kanidm sign-in at the edge, group `launchpad_admins` | Everyone else |
| The VM's firewall takes the port from the edge alone, and the service checks the address again | Other VMs that name themselves in a header |
| A change needs the page's own `Origin` | Other sites in your browser |
| The key is in sops, for this VM alone | Reading it from the repository |
| The page takes a host only with its key in `modules/system/deploy/host-keys.json` | Another machine that answers in its place |
| The router opens ssh from this VM to the hosts it deploys, to nothing else in the lab | The rest of management and the home |

Whoever takes over the edge or this VM can deploy to every host. The VM trusts CI's cache, as the WSL box does
([cache](../cache/README.md)).

Making new VMs from the page (`services.launchpad.newVMs`) is off. It needs a GitHub token that can write here.

## Set up

1. Make the VM's host key and the page's key, on the WSL box, in the checkout:

   ```sh
   install -d -m 700 ~/launchpad-vm/etc/ssh
   ssh-keygen -q -t ed25519 -N "" -C root@launchpad -f ~/launchpad-vm/etc/ssh/ssh_host_ed25519_key
   ssh-keygen -q -t ed25519 -N "" -C launchpad -f ~/launchpad-key
   nix run nixpkgs#ssh-to-age -- -i ~/launchpad-vm/etc/ssh/ssh_host_ed25519_key.pub
   cp ~/launchpad-key.pub modules/system/deploy/page.pub
   openssl rand -base64 32 | tr -- '+/' '-_'
   ```

2. Add the age key to `.sops.yaml` as `host_launchpad`, with this rule. Then the secrets, and commit all of it with `page.pub`:

   ```yaml
   - path_regex: ^hosts[\\/]virtual[\\/]launchpad[\\/]secrets\.yaml$
     key_groups:
       - age:
         - *admin_desktop
         - *admin_laptop
         - *host_launchpad
   ```

   ```sh
   sops hosts/virtual/launchpad/secrets.yaml   # deploy-ssh-key: | <~/launchpad-key, indented>
   sops secrets/sso.yaml                    # ionos-de-launchpad: <the last line of step 1>
   git add .sops.yaml hosts/virtual/launchpad secrets/sso.yaml modules/system/deploy/page.pub
   rm ~/launchpad-key
   ```

3. Pin the hosts' keys, from the ones that the WSL box knows. A host without its key there shows as unreachable. Look at
   the change and commit it:

   ```sh
   homelab-deploy host-keys > /tmp/host-keys.json
   mv /tmp/host-keys.json modules/system/deploy/host-keys.json
   git diff modules/system/deploy
   ```

4. Let the VM reach the hypervisors and the edge, on the router. `homelab-router` makes the rules to the VMs and from the
   edge, not these. Home's ssh, the time, the logs and the internet are open to every zone already.

   ```routeros
   /ip firewall filter add chain=forward action=accept connection-state=new protocol=tcp dst-port=22 src-address=10.100.5.10 dst-address=10.90.0.0/24 comment="labs: deploy to the hypervisors" place-before=[find comment="labs: nothing private"]
   /ip firewall filter add chain=forward action=accept connection-state=new protocol=tcp dst-port=22 src-address=10.100.5.10 dst-address=10.0.0.1 comment="labs: deploy to the edge" place-before=[find comment="labs: nothing private"]
   ```

5. Deploy the hypervisors, one per run, so they pin `10.100.5.10` and take the page's key. Install the VM
   ([hosts/README.md](../../../hosts/README.md#add-a-vm)) with `--extra-files ~/launchpad-vm`, then:

   ```sh
   homelab-router apply
   homelab-deploy switch auth ionos-de
   homelab-deploy switch monitoring dls mcp-data mcp-sandbox mcp-web dev partdb paperless inventree balance llm
   rm -r ~/launchpad-vm
   ```

   A host that was not deployed since step 2 does not know the page's key, and shows as unreachable.

## First contact

Look before you deploy anything from the page:

1. Run `homelab-deploy status` on the WSL box. Each host on the page must run the same commit. `launchpad` and `contexthole`
   show no commit there.
2. Press Compare for one host. It builds the host and changes nothing on it.

## First trial

A branch that changes one file in `/etc` of `dls`, so nothing restarts. Make it from a `main` that has `page.pub`: an older
one takes the page's key off the host.

```sh
git switch main && git pull && git switch -c try-trial
sed -i '/system.stateVersion/a\  environment.etc."trial".text = "a branch";' hosts/virtual/dls/default.nix
git commit -am "dls: a file to try a trial with" && git push -u origin try-trial
```

1. Note the commit of `dls` on the page. Under Branches, try `try-trial` on `dls` for 15 minutes.
2. While it is on, `/etc/trial` is there on `dls`. Do not press anything.
3. After it, `dls` runs its old commit again, `/etc/trial` is gone, and `systemctl is-active launchpad-trial.timer`
   says `inactive`. Delete the branch.

## When the page is down

The WSL box needs nothing from the page or its VM: it has its own key and its own route to every host.

| What is down | How to deploy |
|---|---|
| The page, its VM, the edge or the sign-in | `homelab-deploy switch <host>` on the WSL box |
| A trial was on | Nothing to do, the host's own timer sends it back |
| The hypervisor that the VM runs on | As above. Ceph has the VM's disk, Incus can start it on another one. |
| The WSL box too | A checkout and an admin's key (`modules/system/keys/admin`) on any machine with Nix at home: `nix run .#homelab-deploy -- switch <host>` |

So keep the WSL box able to deploy. Deploying `launchpad` itself from there shows each time that it still can.
