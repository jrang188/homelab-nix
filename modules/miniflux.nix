{
  config,
  lib,
  ...
}:
let
  cfg = config.homelab.miniflux;
  port = 8080;
in
{
  options.homelab.miniflux = {
    enable = lib.mkEnableOption "Miniflux, the RSS reader";

    baseUrl = lib.mkOption {
      type = lib.types.str;
      description = ''
        Public URL Miniflux generates links and cookies against. Must match
        the Tailscale Service name (e.g. https://miniflux.<tailnet>.ts.net),
        or logins bounce.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # CREATE_ADMIN defaults to 1, so the module asserts a credentials file.
    # EnvironmentFiles are read by systemd as root, so no owner is needed.
    sops.secrets."miniflux-admin-user" = { };
    sops.secrets."miniflux-admin-password" = { };
    sops.templates."miniflux-admin-env" = {
      content = ''
        ADMIN_USERNAME=${config.sops.placeholder."miniflux-admin-user"}
        ADMIN_PASSWORD=${config.sops.placeholder."miniflux-admin-password"}
      '';
      restartUnits = [ "miniflux.service" ];
    };

    services.miniflux = {
      enable = true;
      adminCredentialsFile = config.sops.templates."miniflux-admin-env".path;

      # createDatabaseLocally = true (the default) adds the miniflux role and
      # database to the shared PostgreSQL instance from modules/postgres.nix.
      config = {
        LISTEN_ADDR = "127.0.0.1:${toString port}";
        BASE_URL = cfg.baseUrl;
        RUN_MIGRATIONS = true;
      };
    };

    # Needs a `miniflux` service approved for this node's tag in the Tailscale
    # console before traffic flows; the NixOS module only writes the config.
    # `advertised` is load-bearing: the set-config route (unlike `tailscale
    # serve --service=...`) does not advertise the endpoint by itself.
    services.tailscale.serve = {
      enable = true;
      services.miniflux = {
        advertised = true;
        endpoints."tcp:443" = "http://127.0.0.1:${toString port}";
      };
    };
  };
}
