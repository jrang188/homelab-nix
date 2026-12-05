{
  config,
  lib,
  ...
}:
let
  cfg = config.homelab.miniflux;
  port = 8080;

  sso = config.homelab.oidc.enable;
  callbackUrl = "${cfg.baseUrl}/oauth2/oidc/callback";
in
{
  imports = [ ./oidc.nix ];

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

    # Pocket ID client secret. It is written into a second environment file
    # (OAUTH2_CLIENT_SECRET) so the value never enters the Nix store; the
    # secret's restartUnits push a rotated value into Pocket ID.
    sops.secrets."miniflux-oidc-client-secret" = lib.mkIf sso {
      restartUnits = [ "pocket-id-clients.service" ];
    };
    sops.templates."miniflux-oidc-env" = lib.mkIf sso {
      content = ''
        OAUTH2_CLIENT_SECRET=${config.sops.placeholder."miniflux-oidc-client-secret"}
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
        # /metrics rides the same loopback listener; METRICS_ALLOWED_NETWORKS
        # defaults to 127.0.0.1/8, so nothing new is exposed. ("1", not
        # `true`: this module's freeform config only accepts strings/ints.)
        METRICS_COLLECTOR = "1";
      }
      // lib.optionalAttrs sso {
        # OAUTH2_USER_CREATION stays 0: Miniflux links an existing local user
        # by the OIDC subject through its authenticated link flow, not by
        # matching a username, so it must never create accounts implicitly.
        OAUTH2_PROVIDER = "oidc";
        OAUTH2_CLIENT_ID = "miniflux";
        OAUTH2_REDIRECT_URL = callbackUrl;
        OAUTH2_OIDC_DISCOVERY_ENDPOINT = config.homelab.oidc.issuer;
        OAUTH2_OIDC_PROVIDER_NAME = "Pocket ID";
        OAUTH2_USER_CREATION = 0;
      };
    };

    # The admin credentials and the OIDC secret are separate files; systemd
    # merges every EnvironmentFile definition.
    systemd.services.miniflux.serviceConfig.EnvironmentFile = lib.mkIf sso [
      config.sops.templates."miniflux-oidc-env".path
    ];

    # Contribute its own scrape job when the observability stack is on.
    # Miniflux's /metrics lives on its existing loopback listener.
    services.prometheus.scrapeConfigs = lib.mkIf config.services.prometheus.enable [
      {
        job_name = "miniflux";
        static_configs = [ { targets = [ "127.0.0.1:${toString port}" ]; } ];
      }
    ];

    homelab.tailscaleServices.miniflux.port = port;

    # Provisioned by modules/pocket-id.nix. The local admin login stays
    # enabled as break-glass; link the existing account once from
    # Settings -> Authentication after the first login.
    homelab.oidc.clients.miniflux = lib.mkIf sso {
      name = "Miniflux";
      callbackUrls = [ callbackUrl ];
      launchUrl = cfg.baseUrl;
      secretFile = config.sops.secrets."miniflux-oidc-client-secret".path;
    };
  };
}
