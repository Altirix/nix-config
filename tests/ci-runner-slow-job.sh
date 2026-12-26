# The slow job in the ci-runner test (tests/ci-runner.nix): a Nix build, then more work. The test says when it starts
# and when it ends, and ends the build by killing its sleep.
until [ -e /run/start-slow-job ]; do sleep 1; done
echo "slow job: builds"
sleep=$(command -v sleep)
nix-build --no-out-link -E "derivation {
  name = \"slow\";
  system = builtins.currentSystem;
  builder = builtins.storePath \"$BASH\";
  args = [ \"-c\" \"\${builtins.storePath \"${sleep%/bin/sleep}\"}/bin/sleep 3600 || echo built > \$out\" ];
}"
echo "slow job: build done"
until [ -e /run/finish-slow-job ]; do sleep 1; done
echo "slow job: done"
