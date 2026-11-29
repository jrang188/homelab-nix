{ config, lib, ... }:
{
  options.homelab.tailnet.domain = lib.mkOption {
    type = lib.types.str;
    example = "tail8255cc.ts.net";
    description = ''
      The tailnet's MagicDNS suffix. Used to build public URLs that must
      match the Tailscale Service names (Miniflux's BASE_URL, Grafana's
      root_url), or logins and redirects bounce.
    '';
  };

  config = {
    services.tailscale = {
      enable = true;
      authKeyFile = config.sops.secrets."tailscale-authkey".path;
      extraUpFlags = [
        # One tag for the single homelab host; it must be listed under
        # tagOwners in the Tailnet ACL, or `tailscale up` fails and
        # tailscaled-autoconnect loops. Note `tailscale set` cannot change
        # tags, so switching tags on a live node needs `tailscale up`
        # (or the admin console), and this flag keeps future logins in sync.
        "--advertise-tags=tag:homelab"
        "--ssh"
      ];
      # Applied on every tailscaled start (tailscaled-set.service), unlike
      # extraUpFlags which only take effect at first login.
      extraSetFlags = [
        "--hostname=liberty-prime"
      ];
    };

    # tailscaled-autoconnect.service is the unit that actually runs `tailscale
    # up` using authKeyFile; anything binding to a Tailscale IP should order
    # after it (per services.tailscale.authKeyFile's own documentation).
    networking.firewall.trustedInterfaces = [ "tailscale0" ];
  };
}
