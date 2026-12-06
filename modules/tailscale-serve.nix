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
  # Prerequisites, both outside this flake:
  #   - the Service object must exist (tailnet/, `tofu apply`). A node can
  #     advertise one, not create it, and `tailscale serve` exits 0
  #     regardless, so a missing service fails silently here.
  #   - the ACL needs a `grants` entry for the service (or its tag) and an
  #     `autoApprovers.services` entry (or a manual console approval).
  #     Approval is a control-plane state, not something this unit can see.
  #     A run that lands before approval converges exits 0 and leaves the VIP
  #     answering 503, and it stays there: restart this unit (or rerun the
  #     `tailscale serve` line) after the control plane settles. Do not debug
  #     the proxy config first; re-advertising is the fix.
  #
  # Removing an entry here does not remove its endpoint from tailscaled's
  # serve config; run `tailscale serve clear svc:<name>` for that.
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
    # A single unit on purpose: each `tailscale serve` call rewrites the
    # shared serve config, so one unit per app would race its siblings.
    # Sequential here, and ordered after autoconnect so the node is joined.
    systemd.services.tailscale-serve-services = {
      description = "Advertise homelab apps as Tailscale Service hosts";
      after = [ "tailscaled-autoconnect.service" ];
      wants = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # Can run before the node has finished joining on a cold boot.
        Restart = "on-failure";
        RestartSec = 10;
      };
      script = lib.concatMapStringsSep "\n" (name: ''
        ${config.services.tailscale.package}/bin/tailscale serve \
          --service=svc:${name} --https=443 http://127.0.0.1:${toString cfg.${name}.port}
      '') (lib.attrNames cfg);
    };
  };
}
