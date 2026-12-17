{ config, lib, pkgs, nodes, utils, ... }:

# The oauth2-proxy instances on loopback that nginx asks who may get in: one per `sso` site, signing browsers in with
# its own client, and one checking the bearer tokens of `oauth` sites (sites.nix names and numbers them).
let
  cfg = config.homelab.web;
  inherit (import ./sites.nix { inherit config lib nodes; }) ssoSites proxies proxyAddress proxyUnit ssoClient ssoSecret;

  oauth2ProxyScript = pkgs.writeShellApplication {
    name = "oauth2-proxy-site";
    runtimeInputs = [ pkgs.oauth2-proxy pkgs.openssl pkgs.coreutils ];
    text = builtins.readFile ./scripts/oauth2-proxy.sh;
  };


  # What every instance shares.
  proxyArgs = name: [
    "--provider=oidc"
    "--http-address=${proxyAddress name}"
    "--upstream=static://202"
    "--email-domain=*"
    "--set-xauthrequest=true"
    # Its request log would carry the callback's authorization codes into the journal and the monitoring VM, nginx logs
    # requests already (without /oauth2/, sso-server.conf). Sign-ins still log as auth lines.
    "--request-logging=false"
    "--reverse-proxy=true"
    "--trusted-proxy-ip=127.0.0.1"
    # Access tokens carry no email, without this it asks the userinfo endpoint and fails.
    "--skip-claims-from-profile-url=true"
    # Kanidm sends no email for people without one, the session is named after the user instead.
    "--oidc-email-claim=preferred_username"
    # Kanidm requires PKCE.
    "--code-challenge-method=S256"
    "--cookie-samesite=lax"
  ];

  # Signing browsers in for one sso site.
  ssoArgs = name: [
    "--oidc-issuer-url=${cfg.sso.issuer}${ssoClient name}"
    "--client-id=${ssoClient name}"
    "--scope=openid profile"
    # Kanidm asks for consent itself, once per client.
    "--approval-prompt=auto"
    # Sessions are renewed with the refresh token this often, someone removed from the issuer's group (or signed
    # out there) loses theirs at the next renewal instead of when the cookie runs out.
    "--cookie-refresh=15m"
  ];

  # Checking oauth sites' bearer tokens: signature, issuer, audience (the client id) and expiry, offline against the
  # issuers' keys. It never signs a browser in, so its client secret is never used.
  oauthArgs = [
    "--oidc-issuer-url=${cfg.oauth.issuer}"
    "--client-id=${cfg.oauth.clientId}"
    "--client-secret=unused"
    "--skip-jwt-bearer-tokens=true"
    # A bad or expired token is a 401 (clients refresh on it), not a 403.
    "--bearer-token-login-fallback=true"
  ] ++ lib.mapAttrsToList (issuer: client: "--extra-jwt-issuers=${issuer}=${client}") cfg.oauth.extraIssuers;
in
{
  config = lib.mkIf (cfg.enable && proxies != [ ]) {
    sops.secrets = lib.mkMerge (lib.mapAttrsToList
      (name: _: {
        ${ssoSecret name} = {
          sopsFile = cfg.sso.secretsFile;
          key = ssoClient name;
          restartUnits = [ "${proxyUnit name}.service" ];
        };
      })
      ssoSites ++ [{
      oauth2-proxy-cookie-secret.restartUnits = map (name: "${proxyUnit name}.service") proxies;
    }]);

    systemd.services = lib.listToAttrs (map
      (name: lib.nameValuePair (proxyUnit name) {
        description = "oauth2-proxy for ${name}";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        environment.SITE = name;
        serviceConfig = {
          ExecStart = utils.escapeSystemdExecArgs ([ (lib.getExe oauth2ProxyScript) ]
            ++ proxyArgs name ++ (if ssoSites ? ${name} then ssoArgs name else oauthArgs));
          DynamicUser = true;
          RuntimeDirectory = proxyUnit name;
          RuntimeDirectoryMode = "0700";
          LoadCredential = [ "cookie-secret:${config.sops.secrets.oauth2-proxy-cookie-secret.path}" ]
            ++ lib.optional (ssoSites ? ${name}) "client-secret:${config.sops.secrets.${ssoSecret name}.path}";
          # It exits while the issuer is unreachable (discovery at start), don't hit the start limit waiting for it.
          Restart = "always";
          RestartSec = 5;
        };
      })
      proxies);
  };
}
