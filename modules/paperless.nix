{
  config,
  lib,
  ...
}:
let
  cfg = config.homelab.paperless;
  port = 28981; # upstream default, so paperless-manage docs stay accurate

  sso = config.homelab.oidc.enable;
  publicUrl = "https://paperless.${config.homelab.tailnet.domain}";
  callbackUrl = "${publicUrl}/accounts/oidc/pocketid/login/callback/";
  # allauth's OpenID Connect provider is configured with a JSON blob. The
  # secret is a sops placeholder here and only resolved when the template is
  # rendered, so it stays out of the Nix store.
  providers = {
    openid_connect = {
      APPS = [
        {
          provider_id = "pocketid";
          name = "Pocket ID";
          client_id = "paperless";
          secret = config.sops.placeholder."paperless-oidc-client-secret";
          settings = {
            server_url = "${config.homelab.oidc.issuer}/.well-known/openid-configuration";
            token_auth_method = "client_secret_basic";
            # django-allauth reads PKCE per app from this lowercase key; the
            # uppercase OAUTH_PKCE_ENABLED is only honoured at provider level,
            # and Pocket ID requires PKCE because the client is configured
            # with pkceEnabled = true.
            oauth_pkce_enabled = true;
          };
        }
      ];
    };
  };
in
{
  imports = [ ./oidc.nix ];

  options.homelab.paperless = {
    enable = lib.mkEnableOption "Paperless-ngx, the document archive";
  };

  config = lib.mkIf cfg.enable {
    # The module generates PAPERLESS_SECRET_KEY itself on first start, so the
    # only secret is the initial superuser password. It is read through
    # LoadCredential, so systemd (root) opens the file, not the app user.
    sops.secrets."paperless-admin-password" = { };

    # Extra environment file, read by systemd as root (the same way the
    # generated secret key is), carrying the allauth provider JSON with the
    # Pocket ID client secret. Rotation re-runs the Pocket ID provisioning
    # unit through the secret's restartUnits.
    sops.secrets."paperless-oidc-client-secret" = lib.mkIf sso {
      restartUnits = [ "pocket-id-clients.service" ];
    };
    sops.templates."paperless-oidc-env" = lib.mkIf sso {
      content = ''
        PAPERLESS_SOCIALACCOUNT_PROVIDERS='${builtins.toJSON providers}'
      '';
      # systemd reads the file as root, but paperless-manage sources it as the
      # paperless user; without the owner, admin commands would fail on the
      # root-only file.
      owner = "paperless";
      group = "paperless";
      mode = "0400";
      # The web unit is the OIDC consumer; there is no `paperless.service`.
      restartUnits = [ "paperless-web.service" ];
    };

    services.paperless = {
      enable = true;
      address = "127.0.0.1";
      port = port;

      environmentFile = lib.mkIf sso config.sops.templates."paperless-oidc-env".path;

      # Sets PAPERLESS_URL. nginx stays off (configureNginx defaults to
      # false) because Tailscale Serve terminates TLS in front of it.
      domain = "paperless.${config.homelab.tailnet.domain}";

      passwordFile = config.sops.secrets."paperless-admin-password".path;

      # Adds the paperless role and database to the shared server in
      # modules/postgres.nix, over its unix socket. Paperless needs a
      # PostgreSQL, not the SQLite it would pick by default.
      database.createLocally = true;

      # PAPERLESS_OCR_LANGUAGE is deliberately unset. Any value makes the NixOS
      # module pass a restricted tesseract `enableLanguages`, which is a
      # different derivation from the one Hydra builds, so tesseract, ocrmypdf
      # and paperless-ngx would all be built locally on every version bump.
      # Paperless already defaults to `eng`, and keeping the full tessdata set
      # also means another OCR language needs no rebuild.
      settings = lib.optionalAttrs sso {
        # allauth is already installed; enabling the provider app is what
        # puts the "Pocket ID" button on the login page. Signups and
        # automatic account creation stay off: link the existing superuser
        # once (My Profile -> connect) instead of minting a second account.
        PAPERLESS_APPS = "allauth.socialaccount.providers.openid_connect";
        PAPERLESS_SOCIALACCOUNT_ALLOW_SIGNUPS = false;
        PAPERLESS_SOCIAL_AUTO_SIGNUP = false;
      };

      # Office documents and e-mail (msg/eml) are not text PDFs: they need
      # Tika to extract text and Gotenberg to render to PDF first. Both run
      # on loopback, and the module wires PAPERLESS_TIKA_ENDPOINT and
      # PAPERLESS_TIKA_GOTENBERG_ENDPOINT itself.
      configureTika = true;
    };

    # Gotenberg defaults to 3000, which is Grafana. Paperless reads the port
    # back out of this option, so moving it here is all that is needed.
    services.gotenberg.port = 3001;

    homelab.tailscaleServices.paperless.port = port;

    # Provisioned by modules/pocket-id.nix. The local superuser password
    # stays enabled as break-glass; link that account once from My Profile
    # -> connect after the first login.
    homelab.oidc.clients.paperless = lib.mkIf sso {
      name = "Paperless-ngx";
      callbackUrls = [ callbackUrl ];
      launchUrl = publicUrl;
      secretFile = config.sops.secrets."paperless-oidc-client-secret".path;
    };
  };
}
