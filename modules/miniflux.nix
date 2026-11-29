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

    # The NixOS `services.tailscale.serve` module only writes a *Service
    # configuration file*, and those endpoints are raw TCP (`tcp:443` ->
    # `http://...`) — no TLS termination, so clients hitting `https://` get a
    # protocol error (`tailscale serve status` confirms: it advertises
    # `http://miniflux...:443`). The CLI path terminates TLS and provisions
    # the cert, so drive it from a unit instead. It also advertises the
    # endpoint, which the config-file route does not do by itself.
    systemd.services."tailscale-serve-miniflux" = {
      description = "Advertise Miniflux as a Tailscale Service host";
      after = [
        "tailscaled-autoconnect.service"
        "miniflux.service"
      ];
      wants = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # Runs before the node is logged in on a cold boot; retry until it is.
        Restart = "on-failure";
        RestartSec = 10;
      };
      script = ''
        ${config.services.tailscale.package}/bin/tailscale serve \
          --service=svc:miniflux --https=443 http://127.0.0.1:${toString port}
      '';
    };
  };
}
