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
        # No outbound connections at all; see the address filter below.
        ANALYTICS_DISABLED = true;
        VERSION_CHECK_DISABLED = true;
        PORT = toString port;
      };

      # Loaded as a systemd credential, so root reads the file.
      credentials.ENCRYPTION_KEY = config.sops.secrets."pocket-id-encryption-key".path;
    };

    # Pocket ID has no bind-address option and listens on 0.0.0.0. tailscale0
    # is a trusted interface in this host's firewall, so that would publish
    # the app as plain HTTP on the tailnet. Allow loopback only — everything
    # that needs to reach it (Tailscale Serve, OIDC clients via the service
    # name) arrives that way.
    systemd.services.pocket-id.serviceConfig = {
      IPAddressAllow = [ "localhost" ];
      IPAddressDeny = "any";
    };

    homelab.tailscaleServices.pocket-id.port = port;
  };
}
