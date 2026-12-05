{
  config,
  lib,
  ...
}:
let
  cfg = config.homelab.oidc;
in
{
  options.homelab.oidc = {
    enable = lib.mkEnableOption "OIDC single sign-on through Pocket ID";

    issuer = lib.mkOption {
      type = lib.types.str;
      default = "https://pocket-id.${config.homelab.tailnet.domain}";
      description = ''
        Public issuer URL. This is what browsers reach and what the apps use
        for OIDC discovery, so it must match Pocket ID's APP_URL.
      '';
    };

    internalUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:1411";
      description = ''
        Loopback base URL for the server-side token, userinfo and JWKS
        endpoints. Pocket ID's INTERNAL_APP_URL is set to this, so discovery
        stays public while the apps do not have to hairpin through Tailscale
        Serve for token exchange.
      '';
    };

    clients = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Display name in Pocket ID.";
            };

            callbackUrls = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              description = "Allowed OIDC redirect URLs.";
            };

            logoutCallbackUrls = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Allowed post-logout redirect URLs.";
            };

            launchUrl = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional launch URL shown on Pocket ID's My Apps page.";
            };

            secretFile = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = ''
                Runtime path to the client secret. Required for confidential
                clients; the provisioning unit reads it as root and supplies it
                to Pocket ID, so it never enters the Nix store.
              '';
            };

            isPublic = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether this is a public (PKCE-only) client.";
            };

            pkceEnabled = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether Pocket ID advertises PKCE for this client.";
            };

            skipConsent = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether to skip the Pocket ID consent screen.";
            };
          };
        }
      );
      default = { };
      description = "OIDC clients to provision in Pocket ID.";
    };
  };

  config = {
    assertions = lib.mapAttrsToList (id: client: {
      assertion = client.isPublic || client.secretFile != null;
      message = "homelab.oidc.clients.${id}: a confidential client needs secretFile";
    }) cfg.clients;
  };
}
