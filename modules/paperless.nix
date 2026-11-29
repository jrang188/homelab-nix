{
  config,
  lib,
  ...
}:
let
  cfg = config.homelab.paperless;
  port = 28981; # upstream default, so paperless-manage docs stay accurate
in
{
  options.homelab.paperless = {
    enable = lib.mkEnableOption "Paperless-ngx, the document archive";
  };

  config = lib.mkIf cfg.enable {
    # The module generates PAPERLESS_SECRET_KEY itself on first start, so the
    # only secret is the initial superuser password. It is read through
    # LoadCredential, so systemd (root) opens the file, not the app user.
    sops.secrets."paperless-admin-password" = { };

    services.paperless = {
      enable = true;
      address = "127.0.0.1";
      port = port;

      # Sets PAPERLESS_URL. nginx stays off (configureNginx defaults to
      # false) because Tailscale Serve terminates TLS in front of it.
      domain = "paperless.${config.homelab.tailnet.domain}";

      passwordFile = config.sops.secrets."paperless-admin-password".path;

      # Adds the paperless role and database to the shared server in
      # modules/postgres.nix, over its unix socket. Paperless needs a
      # PostgreSQL, not the SQLite it would pick by default.
      database.createLocally = true;

      settings = {
        # tesseract gets this language compiled in by the module's package
        # override; `eng` is already there, listing it here documents intent.
        PAPERLESS_OCR_LANGUAGE = "eng";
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
  };
}
