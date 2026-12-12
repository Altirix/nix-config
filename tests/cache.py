machine.wait_for_unit("atticd.service")
machine.wait_for_open_port(8080)

with subtest("the signing key is root's alone and survives restarts"):
    machine.succeed("test \"$(stat -c '%a %U' /var/lib/atticd-token-key/env)\" = '600 root'")
    key = machine.succeed("sha256sum /var/lib/atticd-token-key/env")
    machine.systemctl("restart atticd-token-key.service atticd.service")
    machine.wait_for_open_port(8080)
    assert machine.succeed("sha256sum /var/lib/atticd-token-key/env") == key

with subtest("a token scoped to one cache creates and pushes to it"):
    admin = machine.succeed("atticd-atticadm make-token --sub test --validity 1h --create-cache ci --pull ci --push ci").strip()
    machine.succeed(f"attic login admin http://127.0.0.1:8080 {admin}")
    # `attic cache configure` always sends a retention period too, which this token may not set.
    machine.succeed("attic cache create admin:ci --public")
    machine.succeed(f"attic push admin:ci {payload}")

with subtest("a public cache serves without a token"):
    machine.succeed("curl -fs http://127.0.0.1:8080/ci/nix-cache-info | grep -F StoreDir")
    machine.succeed(f"curl -fs http://127.0.0.1:8080/ci/{hash}.narinfo | grep -F '{payload}'")

with subtest("a pull-only token can't push"):
    reader = machine.succeed("atticd-atticadm make-token --sub reader --validity 1h --pull ci").strip()
    machine.succeed(f"attic login reader http://127.0.0.1:8080 {reader}")
    machine.fail("attic push reader:ci /etc/hostname")
