# The lab's router, as far as nix-config decides it. The router's own config and policy are in Altirix/Mikrotik.
# desired.nix makes the names and rules from every host's config with these, README.md says how they get there.
{
  # The REST API, reached from home.
  url = "https://10.10.0.1";
  # Where `homelab-router snapshot` reads the export.
  ssh = "admin@10.10.0.1";

  export = {
    # Secrets that `/export hide-sensitive` leaves in: RouterOS only hides the fields it knows as secret, and a key
    # inside a URL is an ordinary value. What matches `secret` right after `before` becomes REDACTED. Both are
    # extended regular expressions, without `#` and without groups.
    redact = [
      # The ThreatFox adlist: the account's auth key is a part of the path.
      { before = "threatfox-api\\.abuse\\.ch/v2/files/exports/"; secret = "[^/\"]+"; }
    ];
    # The files that `homelab-router backup` writes in a clone of Altirix/Mikrotik: the export without its secrets,
    # and the export with them, which sops encrypts with the key that the clone's .sops.yaml names.
    files = {
      plain = "rb4011.rsc";
      secret = "rb4011.secret.rsc";
    };
  };

  dns = {
    # On every record nix-config owns.
    comment = "nix-config";
    # Instances that are not hosts of this flake (`otherAddresses` in modules/compute.nix).
    extra = {
      "win11.labs.internal" = "10.100.3.10";
    };
  };

  edge = {
    # The router's interface to the edge.
    interface = "wg-vpn";
    # The rule that lets a front door reach host `name` on the ports it serves there.
    comment = name: "labs: edge to ${name}";
    # New rules go above this one: the drop for everything else from the edge.
    before = "labs: edge only to its sites";
  };
}
