{
  config,
  lib,
  ...
}:
let
  cfg = config.homelab.tailscaleServices;
in
{
  # One Tailscale Service host per app, keyed by service name. This drives
  # the `tailscale serve --service=... --https=...` CLI rather than the
  # `services.tailscale.serve` module: that module only writes a Service
  # configuration file, whose endpoints are raw TCP (tcp:443 -> http://...),
  # so it neither terminates TLS nor advertises the endpoint. The CLI does
  # both, and provisions the certificate.
  #
  # Each service still needs, in the Tailscale ACL:
  #   - a `grants` entry (`dst: ["svc:<name>"]`), because `*` does not
  #     expand to Services, and
  #   - an `autoApprovers.services` entry (or a manual console approval).
  options.homelab.tailscaleServices = lib.mkOption {
    default = { };
    description = ''
      Apps to advertise as Tailscale Service hosts (`svc:<name>`), keyed by
      service name. Each entry proxies HTTPS on the service's tailnet DNS
      name to http://127.0.0.1:<port>.
    '';
    type = lib.types.attrsOf (
      lib.types.submodule {
        options.port = lib.mkOption {
          type = lib.types.port;
          description = "Loopback port the app listens on.";
        };
      }
    );
  };

  config = lib.mkIf (cfg != { }) {
    systemd.services = lib.mapAttrs' (
      name: svc:
      lib.nameValuePair "tailscale-serve-${name}" {
        description = "Advertise ${name} as a Tailscale Service host";
        after = [ "tailscaled-autoconnect.service" ];
        wants = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          # On a cold boot this can run before the node has joined the
          # tailnet, so retry instead of leaving the endpoint unadvertised.
          Restart = "on-failure";
          RestartSec = 10;
        };
        script = ''
          ${config.services.tailscale.package}/bin/tailscale serve \
            --service=svc:${name} --https=443 http://127.0.0.1:${toString svc.port}
        '';
      }
    ) cfg;
  };
}
