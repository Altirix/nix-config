# Working from a cloud session

A cloud container has no KVM, no way into the lab, and a proxy that signs TLS again. Last update: 2026-12-25.

| Task | Command or note |
|---|---|
| Use the lab's cache | Only if the session may reach `cache.peacocks.me`. Read the public key from a `checks` job log (`extra-trusted-public-keys`). Add `--option extra-substituters https://cache.peacocks.me/ci --option extra-trusted-public-keys <key>`. Keep signature checks on. |
| Run a VM test without KVM | Add `--option system-features "nixos-test kvm benchmark big-parallel"`. It takes about 10 minutes for `balance`. `monitoring` runs into the driver's time limit: start `release.yml` on the branch for it. A VM must boot within 300 s: at most four at once, so no more than two of the `restore-*` tests together (9 to 20 minutes each). `restore-paperless` does not run here: its web server needs more open files than the container allows. CI runs it. |
| Memory | Run `nix flake check` and a VM test one after the other, not together. |
| Try a nix-packages change | `--override-input nix-packages path:<checkout> --no-write-lock-file` |
| Pin a nix-packages commit | `nix flake lock --override-input nix-packages github:Altirix/nix-packages/<rev>`. It keeps `original`. Pin a commit of `main` before the merge. |
| Update every input | `nix flake update` fails: GitHub refuses repositories that are not attached. Start `update-flake-lock.yml` instead. |
| Get one input that GitHub refuses | `nix flake prefetch "git+https://github.com/<owner>/<repo>?rev=<rev>&shallow=1"`. The hash is the one in `flake.lock`. |
| A download in the build sandbox | Add `--option extra-sandbox-paths /root/.ccr/ca-bundle.crt`, the sandbox does not have the proxy's CA. |
