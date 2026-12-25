# Finance (modules/services/finance), at finance.peacocks.me through the edge. A VM of its own: it holds the keys of banks
# and brokers, so nothing that strangers may use runs beside it.
{
  system.stateVersion = "26.11";

  # The API (Node), PostgreSQL and Caddy. The default 1 GiB is tight for Node beside PostgreSQL.
  homelab.vm.memory = "2GiB";

  homelab.finance = {
    enable = true;
    url = "https://finance.peacocks.me";
    # The Kanidm client is homelab.sso.server.apps.finance on auth.
    sso = {
      domain = "auth.peacocks.me";
      secretsFile = ../../../secrets/finance-sso.yaml;
    };
    prices.enable = true;
  };
}
