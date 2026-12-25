# The lab's SSO (modules/services/sso), at auth.peacocks.me through the edge.
{
  system.stateVersion = "26.05";

  homelab.sso.server = {
    enable = true;
    domain = "auth.peacocks.me";
    gateways = [ "ionos-de" ];
    # Its key is kanidm-tls-key in secrets.yaml (modules/services/sso/README.md).
    certificate = ./tls.pem;
    # Its gateways' site clients' secrets (modules/services/sso/README.md).
    secretsFile = ../../../secrets/sso.yaml;
    # Balance's accounts (modules/services/balance). Its secret is shared with the balance host.
    apps.balance = {
      title = "Balance";
      url = "https://balance.peacocks.me";
      redirectPath = "/v1/accounts/sso/callback";
      groups = [ "balance_users" ];
      secretsFile = ../../../secrets/balance-sso.yaml;
    };
    # Finance (modules/services/finance), on the balance host too, so its secret is in the same file. It reads the
    # groups from the ID token.
    apps.finance = {
      title = "Finance";
      url = "https://finance.peacocks.me";
      redirectPath = "/v1/session/callback";
      groups = [ "finance_users" "immich_users" "immich_admins" ];
      scopes = [ "openid" "groups" ];
      secretsFile = ../../../secrets/balance-sso.yaml;
    };
    # Immich (modules/services/immich).
    apps.immich = {
      title = "Photos";
      url = "https://photos.peacocks.me";
      redirectPath = "/auth/login";
      # The phone app.
      extraRedirects = [ "app.immich:///oauth-callback" ];
      groups = [ "immich_users" ];
      scopes = [ "openid" "email" "profile" ];
      claims.immich_role.immich_admins = "admin";
      shortUsername = true;
      secretsFile = ../../../secrets/immich.yaml;
    };
    people.altirix = {
      displayName = "Altirix";
      # mcp_users: Kanidm sign-in for MCP (Claude's connectors and Claude Code). What it opens is set on Switchboard's
      # Scopes page, for the user's Kanidm id.
      groups = [ "web_users" "monitoring_users" "code_users" "balance_users" "finance_users" "switchboard_admins" "mcp_users" ];
      # The Kanidm id (`kanidm person get altirix`, after deploying auth), so the MCP logs show the name.
      # uuid = "<id>";
    };
  };
}
