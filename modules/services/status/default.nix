{ config, lib, pkgs, ... }:

# A public status page (README.md): Gatus on loopback checks each site every minute the way a visitor does, and a
# homelab.web site in front of it shows the result. Read-only, no accounts, no alerts: the monitoring VM's SiteDown
# tells the phone.
let
  cfg = config.homelab.status;

  # Every https site of homelab.web on this host, at its first domain, but the status page's own and those that are not
  # for everyone (`allow`): the check would only see their 403.
  sites = lib.filterAttrs (_: s: s.https && s.allow == null && s.domains != [ ] && !(lib.elem cfg.domain s.domains))
    (config.homelab.web.sites or { });

  generated = pkgs.writeText "gatus-generated.json" (builtins.toJSON {
    web = {
      address = "127.0.0.1";
      inherit (cfg) port;
    };
    ui = {
      inherit (cfg) title;
      header = cfg.title;
    };
    endpoints = lib.mapAttrsToList (name: url: { inherit name url; group = "Sites"; }) cfg.targets;
  });
  # config/gatus.yml, with the generated parts and each endpoint on top of config/endpoint.yml.
  configFile = pkgs.runCommand "gatus.yaml" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
    yq eval-all '
      select(fileIndex == 0) as $base | select(fileIndex == 1) as $endpoint | select(fileIndex == 2) as $generated
      | $base * ($generated | .endpoints |= map($endpoint * .)) | ... comments = ""
    ' -P ${./config/gatus.yml} ${./config/endpoint.yml} ${generated} > $out
  '';
in
{
  options.homelab.status = {
    enable = lib.mkEnableOption "a public status page with Gatus";
    domain = lib.mkOption {
      type = lib.types.str;
      example = "status.example.com";
      description = "Name of the site in front of the status page.";
    };
    title = lib.mkOption {
      type = lib.types.str;
      default = "Status";
      description = "Title of the page.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 8085;
      description = "Port Gatus listens on, on loopback (127.0.0.1) only.";
    };
    targets = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = lib.mapAttrs (_: s: "https://${lib.head s.domains}/") sites;
      defaultText = lib.literalMD ''
        each https site in `homelab.web.sites` without `allow` but the status page's own, named as there, at `https://<first domain>/`
      '';
      description = ''
        What the page shows: a name to the URL checked every minute. Everyone can read the names and whether each is
        up, so leave out what shouldn't be public.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.gatus = {
      enable = true;
      inherit configFile;
    };
  };
}
