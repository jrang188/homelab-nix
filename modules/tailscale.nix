{ config, ... }:
{
  services.tailscale = {
    enable = true;
    authKeyFile = config.sops.secrets."tailscale-authkey".path;
    extraUpFlags = [
      # Tag naming convention (shared with ../opentofu-infra): tag:k8s-<role>
      # or tag:k8s-<role>-<location>. Requires tag:k8s-agent-home to be owned
      # in the Tailnet ACL's tagOwners before this applies cleanly. Kept as-is
      # after the k3s teardown: renaming it needs a matching tagOwners change
      # first, or `tailscale up` fails and tailscaled-autoconnect loops.
      "--advertise-tags=tag:k8s-agent-home"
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
}
