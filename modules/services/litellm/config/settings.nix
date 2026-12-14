# LiteLLM's own settings (config.yaml) that are the same on every host. Models and secrets come from the options.
{
  router_settings = {
    # A flaky provider gets a second try before the client sees an error.
    num_retries = 2;
    timeout = 600;
  };
  litellm_settings = {
    # Clients send fields not every provider knows (Claude Code does): drop them instead of failing the call.
    drop_params = true;
    # No call home: no usage report, no model price list fetched at start (it ships with the package).
    telemetry = false;
  };
}
