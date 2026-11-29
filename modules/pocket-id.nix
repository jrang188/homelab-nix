{
  config,
  lib,
  ...
}:
let
  cfg = config.homelab.pocketId;
  port = 1411; # upstream default
in
{
  options.homelab.pocketId = {
    enable = lib.mkEnableOption "Pocket ID, the passkey OIDC provider";
  };

  config = lib.mkIf cfg.enable {
    # Base64 key that encrypts the stored signing material. Losing it means
    # every OIDC client has to be re-registered, and there are no backups
    # (ADR-0004), so treat it like the host's own SSH key.
    sops.secrets."pocket-id-encryption-key" = { };

    services.pocket-id = {
      enable = true;

      settings = {
        APP_URL = "https://pocket-id.${config.homelab.tailnet.domain}";
        # Tailscale Serve terminates TLS and sets X-Forwarded-*, so without
        # this Pocket ID builds http:// links and passkey registration fails.
        TRUST_PROXY = true;
        # No outbound connections at all.
        ANALYTICS_DISABLED = true;
        VERSION_CHECK_DISABLED = true;
        PORT = toString port;
        # Both listeners default to 0.0.0.0, and tailscale0 is a trusted
        # interface in this host's firewall, so the defaults would publish
        # plain HTTP on the tailnet. ACTORS_* is Pocket ID's internal worker
        # listener (1414), same problem.
        HOST = "127.0.0.1";
        ACTORS_HOST = "127.0.0.1";
      };

      # Loaded as a systemd credential, so root reads the file.
      credentials.ENCRYPTION_KEY = config.sops.secrets."pocket-id-encryption-key".path;
    };

    homelab.tailscaleServices.pocket-id.port = port;

    # Until the first admin passkey is registered the app serves an open
    # /setup page, and the ACL grant for tag:homelab-svc covers every member.
    # Claim it straight after the first start.
  };
}
