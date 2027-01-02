{ lib, pkgs, ... }:

# homelab-deploy's activation and rollback (modules/system/deploy): `deployer` switches `target` to generations built
# with the test, the way the tool deploys a real host once its closure is built. A good one is confirmed, one with a
# unit that fails is switched back by the deployer, and one that moves sshd off port 22 cuts the deployer off, so the
# target has to switch back on its own. The deployer has never seen the target: its host key is kept on the first
# deploy, and a key that changes later is refused. A host that somebody else has locked is left alone. Building and the flake's host list need the real flake and are not
# covered.
let
  keys = import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs;
  deploy = pkgs.callPackage ../modules/system/deploy/package.nix { };

  # What the real hosts have that the deploy relies on (modules/system/ssh.nix, modules/default.nix).
  target = {
    services.openssh.enable = true;
    users.users.admin = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
      openssh.authorizedKeys.keys = [ keys.snakeOilPublicKey ];
    };
    security.sudo.wheelNeedsPassword = false;
    nix.settings.trusted-users = [ "root" "@wheel" ];
    # Test VMs leave switch-to-configuration out, real hosts have it. They boot the kernel directly, the switch has
    # no bootloader to install.
    system.switch.enable = true;
    boot.loader.grub.enable = false;
    environment.etc.generation.text = lib.mkDefault "base";
  };

  # Generations of the target to deploy, each says which it is in /etc/generation.
  generations = {
    good = {
      environment.etc.generation.text = "good";
    };
    broken = {
      environment.etc.generation.text = "broken";
      systemd.services.deploy-test-broken = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.coreutils}/bin/false";
        };
      };
    };
    cutoff = {
      environment.etc.generation.text = "cutoff";
      services.openssh.ports = [ 2222 ];
    };
  };

  # Short enough for the test, long enough for a switch under emulation.
  timing = "--rollback-after 240 --settle-timeout 120 --hold 5";
in
{
  name = "deploy";

  nodes = {
    target = { extendModules, ... }: {
      imports = [ target ];
      # The target's own config with each generation's changes on top, so switching to one keeps the test's VM setup.
      system.build.deployTest = lib.mapAttrs
        (_: generation: (extendModules { modules = [ generation ]; }).config.system.build.toplevel)
        generations;
    };

    deployer = { nodes, ... }: {
      environment.systemPackages = [ deploy ];
      # Built by the test, the deployer copies them to the target like a closure built on the deploy box.
      virtualisation.additionalPaths = lib.attrValues nodes.target.system.build.deployTest;
      nix.settings.experimental-features = [ "nix-command" ];
    };
  };

  testScript = { nodes, ... }:
    let
      g = nodes.target.system.build.deployTest;
    in
    ''
      start_all()
      target.wait_for_unit("multi-user.target")
      deployer.wait_for_unit("multi-user.target")
      deployer.succeed("install -D -m 600 ${keys.snakeOilPrivateKey} /root/.ssh/id_ed25519")
      # Waits for sshd without keeping its key: known_hosts stays empty, like a host never deployed to.
      deployer.wait_until_succeeds(
          "ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null admin@target true",
          timeout=120,
      )
      deployer.fail("ssh-keygen -F target")

      def current():
          return target.succeed("readlink -f /run/current-system").strip()

      def deploy(toplevel):
          rc, out = deployer.execute(f"homelab-deploy activate ${timing} admin@target {toplevel} 2>&1")
          print(out)
          return rc, out

      with subtest("a host that is not known is refused when only known ones may be"):
          rc, out = deployer.execute("HOMELAB_DEPLOY_STRICT=1 homelab-deploy activate ${timing} admin@target ${g.good} 2>&1")
          assert rc == 1 and "verification failed" in out, out
          deployer.fail("ssh-keygen -F target")

      with subtest("a healthy generation is switched to and confirmed, on a host not in known_hosts yet"):
          rc, out = deploy("${g.good}")
          assert rc == 0, f"exit {rc}"
          deployer.succeed("ssh-keygen -F target")
          assert current() == "${g.good}"
          target.succeed("grep -x good /etc/generation")
          target.fail("systemctl is-active homelab-deploy-rollback.timer")
          target.fail("test -e /run/homelab-deploy.lock")

      with subtest("a host that another deploy has locked is left alone"):
          deployer.succeed("HOMELAB_DEPLOY_WHO='the page, for it' homelab-deploy lock --lock-id one --for 600 target")
          rc, out = deploy("${g.broken}")
          assert rc == 1 and "the page, for it, until" in out, out
          assert current() == "${g.good}"
          deployer.fail("homelab-deploy lock --lock-id two --for 600 target")
          # Its owner goes on, and still has it after.
          rc, out = deployer.execute("homelab-deploy activate ${timing} --lock-id one admin@target ${g.good} 2>&1")
          assert rc == 0, out
          target.succeed("grep -x one /run/homelab-deploy.lock")
          deployer.succeed("homelab-deploy unlock --lock-id two target")
          target.succeed("grep -x one /run/homelab-deploy.lock")
          deployer.succeed("homelab-deploy unlock target")
          target.fail("test -e /run/homelab-deploy.lock")

      with subtest("a lock ends by itself, and a host that does not answer does not hold up one that may be down"):
          deployer.succeed("homelab-deploy lock --lock-id one --for 0 target")
          deployer.succeed("homelab-deploy lock --lock-id two --for 600 --also nowhere target", "homelab-deploy unlock --lock-id two target")

      with subtest("a unit failing after the switch rolls the target back"):
          rc, out = deploy("${g.broken}")
          assert rc == 1, f"exit {rc}"
          assert "deploy-test-broken.service" in out, "the failed unit is not reported"
          assert current() == "${g.good}"
          target.succeed("grep -x good /etc/generation")
          # Its failed state is cleared, the unit only existed in the rolled back generation.
          target.fail("systemctl is-failed deploy-test-broken.service")
          target.fail("systemctl is-active homelab-deploy-rollback.timer")

      with subtest("a target the switch cuts off switches back on its own"):
          rc, out = deploy("${g.cutoff}")
          assert rc == 1, f"exit {rc}"
          assert "rolled itself back" in out, "the target's own rollback is not reported"
          assert current() == "${g.good}"
          target.succeed("grep -x good /etc/generation")
          deployer.succeed("ssh -o BatchMode=yes admin@target true")

      with subtest("after the rollbacks a deploy still goes through"):
          rc, out = deploy("${g.good}")
          assert rc == 0, f"exit {rc}"

      with subtest("a host whose key changed is refused, and nothing is switched"):
          deployer.succeed(
              "ssh-keygen -q -t ed25519 -N ''' -f /tmp/other",
              "sed -i \"s|^target .*|target $(cut -d ' ' -f 1,2 /tmp/other.pub)|\" /root/.ssh/known_hosts",
          )
          rc, out = deploy("${g.broken}")
          assert rc != 0, "a changed host key was accepted"
          assert "verification failed" in out, "ssh's refusal is not reported"
          assert current() == "${g.good}"
    '';
}
