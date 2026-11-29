{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Prometheus, node_exporter, Grafana and Alertmanager, all on loopback.
  # Nothing here is exposed on the tailnet yet: reach them over SSH, e.g.
  #   ssh -L 3000:127.0.0.1:3000 root@liberty-prime
  # A `svc:grafana` endpoint lands with the first app commit, once the
  # Tailscale ACL tag has been renamed and the service approved.
  grafanaPort = 3000;
  prometheusPort = 9090;
  alertmanagerPort = 9093;
in
{
  # Grafana resolves `$__file{}` at startup, so a rotated secret only takes
  # effect after a restart. Both are read by the grafana user.
  sops.secrets."grafana-secret-key" = {
    owner = "grafana";
    mode = "0400";
    restartUnits = [ "grafana.service" ];
  };
  sops.secrets."grafana-admin-password" = {
    owner = "grafana";
    mode = "0400";
    restartUnits = [ "grafana.service" ];
  };

  # Alertmanager is a DynamicUser unit, so it cannot reliably read a file
  # owned by a user that only exists while the unit runs. nixpkgs feeds its
  # config through envsubst from `environmentFile` into the unit's private
  # tmpfs instead, and systemd reads the environment file as root.
  sops.secrets."discord-webhook-url" = { };
  sops.templates."alertmanager-env" = {
    content = ''
      DISCORD_WEBHOOK=${config.sops.placeholder."discord-webhook-url"}
    '';
    restartUnits = [ "alertmanager.service" ];
  };

  services.prometheus = {
    enable = true;
    listenAddress = "127.0.0.1";
    port = prometheusPort;
    retentionTime = "30d";
    # No first-class option for the size cap.
    extraFlags = [ "--storage.tsdb.retention.size=8GB" ];

    globalConfig = {
      scrape_interval = "30s";
      evaluation_interval = "30s";
    };

    scrapeConfigs = [
      {
        job_name = "prometheus";
        static_configs = [ { targets = [ "127.0.0.1:${toString prometheusPort}" ]; } ];
      }
      {
        job_name = "node";
        static_configs = [
          { targets = [ "127.0.0.1:${toString config.services.prometheus.exporters.node.port}" ]; }
        ];
      }
    ];

    alertmanagers = [
      {
        static_configs = [ { targets = [ "127.0.0.1:${toString alertmanagerPort}" ]; } ];
      }
    ];

    # Checked with `promtool check rules` at build time.
    ruleFiles = [ ./alerts.yml ];
  };

  services.prometheus.exporters.node = {
    enable = true;
    listenAddress = "127.0.0.1";
    enabledCollectors = [
      "systemd"
      "processes"
    ];
  };

  services.prometheus.alertmanager = {
    enable = true;
    listenAddress = "127.0.0.1";
    port = alertmanagerPort;
    environmentFile = config.sops.templates."alertmanager-env".path;

    # The config contains `$DISCORD_WEBHOOK`, which is not a URL until
    # envsubst runs at unit start, so amtool cannot validate it at build time.
    checkConfig = false;

    configuration = {
      route = {
        receiver = "discord";
        group_by = [ "alertname" ];
        group_wait = "30s";
        group_interval = "5m";
        repeat_interval = "4h";
      };
      receivers = [
        {
          name = "discord";
          discord_configs = [
            {
              webhook_url = "$DISCORD_WEBHOOK";
              send_resolved = true;
            }
          ];
        }
      ];
    };
  };

  services.grafana = {
    enable = true;
    settings = {
      server = {
        http_addr = "127.0.0.1";
        http_port = grafanaPort;
        # TLS terminates at Tailscale Serve, so the default root_url
        # (https://<domain>:<http_port>) would break redirects.
        domain = "grafana.${config.homelab.tailnet.domain}";
        root_url = "https://grafana.${config.homelab.tailnet.domain}/";
      };
      security = {
        secret_key = "$__file{${config.sops.secrets."grafana-secret-key".path}}";
        admin_password = "$__file{${config.sops.secrets."grafana-admin-password".path}}";
      };
      users.allow_sign_up = false;
      analytics = {
        reporting_enabled = false;
        check_for_updates = false;
      };
    };

    provision = {
      datasources.settings.datasources = [
        {
          name = "Prometheus";
          uid = "prometheus";
          type = "prometheus";
          access = "proxy";
          url = "http://127.0.0.1:${toString prometheusPort}";
          isDefault = true;
          editable = false;
        }
      ];
      dashboards.settings.providers = [
        {
          name = "liberty-prime";
          type = "file";
          disableDeletion = true;
          allowUiUpdates = false;
          updateIntervalSeconds = 60;
          options.path = ./dashboards;
        }
      ];
    };
  };

  homelab.tailscaleServices.grafana.port = grafanaPort;
}
