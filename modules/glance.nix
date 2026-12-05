{
  config,
  lib,
  ...
}:
let
  cfg = config.homelab.glance;
  # Miniflux already owns Glance's default 8080.
  port = 8090;
in
{
  options.homelab.glance = {
    enable = lib.mkEnableOption "Glance, the feed dashboard";
  };

  config = lib.mkIf cfg.enable {
    # Authentication is the only state Glance needs: the cookie signing key
    # and the one admin password. Both are read by the module's root
    # ExecStartPre when it renders /run/glance/glance.yaml (UMask 0077,
    # chowned to the DynamicUser), so they never enter the Nix store.
    sops.secrets."glance-auth-secret" = { };
    sops.secrets."glance-admin-password" = { };

    services.glance = {
      enable = true;

      settings = {
        server = {
          # Never 0.0.0.0: tailscale0 is trusted, so that would publish plain
          # HTTP on the tailnet outside the Service.
          host = "127.0.0.1";
          port = port;
        };

        branding = {
          "app-name" = "Homelab";
          "hide-footer" = true;
        };

        auth = {
          "secret-key" = {
            _secret = config.sops.secrets."glance-auth-secret".path;
          };
          users.admin.password = {
            _secret = config.sops.secrets."glance-admin-password".path;
          };
        };

        pages = [
          {
            name = "Home";
            columns = [
              {
                size = "small";
                widgets = [
                  { type = "clock"; }
                  {
                    type = "server-stats";
                    servers = [
                      {
                        type = "local";
                        name = "liberty-prime";
                      }
                    ];
                  }
                ];
              }
              {
                size = "full";
                widgets = [
                  {
                    type = "bookmarks";
                    groups = [
                      {
                        title = "Services";
                        links = [
                          {
                            title = "Miniflux";
                            url = "https://miniflux.${config.homelab.tailnet.domain}";
                          }
                          {
                            title = "Karakeep";
                            url = "https://karakeep.${config.homelab.tailnet.domain}";
                          }
                          {
                            title = "Grafana";
                            url = "https://grafana.${config.homelab.tailnet.domain}";
                          }
                          {
                            title = "Paperless";
                            url = "https://paperless.${config.homelab.tailnet.domain}";
                          }
                          {
                            title = "Pocket ID";
                            url = "https://pocket-id.${config.homelab.tailnet.domain}";
                          }
                        ];
                      }
                    ];
                  }
                ];
              }
              {
                size = "small";
                widgets = [
                  {
                    type = "releases";
                    # Unauthenticated GitHub API: cache hard enough to stay
                    # well under the 60 requests/hour limit.
                    cache = "1d";
                    limit = 8;
                    repositories = [
                      "glanceapp/glance"
                      "karakeep-app/karakeep"
                      "grafana/grafana"
                      "miniflux/v2"
                      "paperless-ngx/paperless-ngx"
                      "pocket-id/pocket-id"
                    ];
                  }
                ];
              }
            ];
          }
        ];
      };
    };

    homelab.tailscaleServices.glance.port = port;
  };
}
