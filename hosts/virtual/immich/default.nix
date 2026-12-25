# Immich (modules/services/immich), phone photos at photos.peacocks.me through the edge. On the storage server, for its share.
{
  system.stateVersion = "26.11";

  homelab.vm = {
    server = "baikal";
    # Face and search models, and converting videos, on the CPU.
    cpus = 6;
    memory = "8GiB";
    # The database and the models. The photos are on the share.
    disk = "64GiB";
  };

  homelab.immich = {
    enable = true;
    url = "https://photos.peacocks.me";
    # The share `photos` (hosts/storage/baikal/storage.nix).
    media = "/srv/photos";
    # The Kanidm client is homelab.sso.server.apps.immich on auth.
    sso = {
      issuer = "https://auth.peacocks.me/oauth2/openid/immich";
      secretsFile = ../../../secrets/immich.yaml;
    };
  };
}
