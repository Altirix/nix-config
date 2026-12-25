# The lab's router, as far as nix-config decides it. The router's own config and policy are in Altirix/Mikrotik.
# desired.nix makes the names and rules from every host's config with these, README.md says how they get there.
{
  # The REST API, reached from home.
  url = "https://10.10.0.1";
  # Where `homelab-router snapshot` reads the export.
  ssh = "admin@10.10.0.1";

  export = {
    # What `/export hide-sensitive` leaves in and a repo must not hold: RouterOS only hides the fields it knows as
    # secret, and a key inside a URL is an ordinary value. What matches `secret` right after `before` becomes REDACTED. Both are
    # extended regular expressions, without `#` and without groups.
    redact = [
      # The ThreatFox adlist: the account's auth key is a part of the path.
      { before = "threatfox-api\\.abuse\\.ch/v2/files/exports/"; secret = "[^/\"]+"; }
      # The header names the router. Its DDNS name is made from it, and that finds the house.
      { before = "^. serial number = "; secret = "[0-9A-Za-z]+"; }
    ];
    # The files that `homelab-router backup` writes in a clone of Altirix/Mikrotik: the export without its secrets,
    # and the export with them, which sops encrypts with the key that the clone's .sops.yaml names.
    files = {
      plain = "rb4011.rsc";
      secret = "rb4011.secret.rsc";
    };
  };

  # The mark of what nix-config owns on the router: the comment of its DNS records, and with ": " the start of the
  # comment of its rules ("nix-config: labs: edge to mcp-data"). `homelab-router apply` removes a record or rule that has
  # the mark and that no host asks for. It never changes or removes anything without the mark, but for one case: a
  # name or rule that nix-config wants and that is on the router without the mark is adopted, and gets the mark.
  owner = "nix-config";

  dns = {
    # Instances that are not hosts of this flake (`otherAddresses` in modules/compute.nix).
    extra = {
      "win.labs.internal" = "10.100.3.10";
    };
  };

  edge = {
    # The router's interface to the edge.
    interface = "wg-vpn";
    # The rule that lets a front door reach host `name` on the ports it serves there. On the router the owner's mark
    # is in front of it. A rule with only this comment, made by hand before the mark, is adopted.
    comment = name: "labs: edge to ${name}";
    # New rules go above this one: the drop for everything else from the edge.
    before = "labs: edge only to its sites";
  };

  # What a VM opens on another (homelab.dials).
  vms = {
    # As `edge.comment`: the owner's mark is in front of it on the router.
    comment = from: to: "labs: ${from} to ${to}";
    # Above every drop between VMs, also the one for all that mcp-sandbox opens. It is the first rule of the lab itself,
    # below the C2 quarantine's.
    before = "labs: home ssh, rdp";
  };
}
