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

    homelab.tailscaleServices.miniflux.port = port;
  };
}
