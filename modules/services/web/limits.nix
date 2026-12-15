# The limits of one location, options shared by homelab.publish.locations.<prefix> (what a host asks for) and a
# site's `limits.<prefix>` (what the site sets over it). null takes the next one: site, then host, then default.
{ lib }:
let
  inherit (lib) mkOption types;
in
{
  limits = {
    timeout = mkOption {
      type = types.nullOr (types.strMatching "[0-9]+[smh]");
      default = null;
      example = "2m";
      description = ''
        How long a request may wait for an answer, and for each part of a streamed answer, e.g. "2m". nginx and
        agentgateway both use it. null: 1h.
      '';
    };
    maxBodySize = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "16m";
      description = "nginx client_max_body_size for the location. null uses the site's.";
    };
    requestsPerMinute = mkOption {
      type = types.nullOr types.ints.positive;
      default = null;
      example = 120;
      description = ''
        Requests each client may make in a minute, burst included (agentgateway, MCP endpoints of `audit` sites
        only). Past it the endpoint answers a JSON-RPC error. null: no limit.
      '';
    };
  };
}
