# Balance (modules/services/balance), at balance.peacocks.me through the edge, and Finance (modules/services/finance), at
# finance.peacocks.me.
{
  system.stateVersion = "26.05";

  # Balance's API and worker and Finance's API (Node), PostgreSQL and Caddy.
  homelab.vm = {
    cpus = 2;
    memory = "2GiB";
  };

  homelab.balance = {
    enable = true;
    url = "https://balance.peacocks.me";
    # Spend and rate limits are on the Balance workspace of the Claude Console.
    scan.enable = true;
    # The Kanidm client is homelab.sso.server.apps.balance on auth.
    sso = {
      enable = true;
      issuer = "https://auth.peacocks.me/oauth2/openid/balance";
      secretsFile = ../../../secrets/balance-sso.yaml;
    };
  };

  homelab.finance = {
    enable = true;
    url = "https://finance.peacocks.me";
    sso = {
      domain = "auth.peacocks.me";
      # Balance's file: the same two hosts read both.
      secretsFile = ../../../secrets/balance-sso.yaml;
    };
    prices.enable = true;
  };

  # Photos and PDFs of a group: 10 GiB, and room for that many files (Balance's defaults are 50 MiB and 500 files).
  # The whole instance keeps Balance's 10 GiB attachment cap (quota.maxInstanceAttachmentBytes), within the 32 GiB
  # disk.
  services.balance.limits.quota = {
    maxAttachmentBytesPerGroup = 10737418240;
    maxAttachmentsPerGroup = 10000;
  };

  # One public group with sample data, "Try the demo" on the start page: anyone can open it and change it, the worker
  # replaces it every 6 hours. Only the operator makes the other groups.
  services.balance.demo.enable = true;
}
