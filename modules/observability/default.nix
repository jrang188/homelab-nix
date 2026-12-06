{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Everything here listens on loopback. Grafana is published for humans as
  # `svc:grafana`; Loki (3100) and the Alloy OTLP receiver (4318) are published
  # as `svc:loki` / `svc:alloy` only so the hermes VM can push ingest to them.
  # Reach everything else over SSH,
  # e.g. `ssh -L 9090:127.0.0.1:9090 root@liberty-prime`.
  grafanaPort = 3000;
  prometheusPort = 9090;
  alertmanagerPort = 9093;
  lokiPort = 3100;
  alloyOtlpPort = 4318;

  alloyConfig = pkgs.writeText "config.alloy" ''
    // Journal -> local Loki. `path` is left unset so Alloy discovers both
    // /var/log/journal and the volatile /run/log/journal.
    //
    // The NixOS alloy module does not validate this file; `checks.alloy-config`
    // (flake.nix) runs `alloy validate` on it in CI. By hand:
    //   nix shell github:NixOS/nixpkgs/0e251e24a4f24e036a084b6b4b2d2491af4167f4#grafana-alloy
    //   alloy validate <this file>
    loki.relabel "journal" {
      forward_to = []

      // Journal fields arrive as __journal_* internal labels and are dropped
      // before the write to Loki unless promoted here. These three are what
      // LogQL per-app and per-severity queries select on.
      rule {
        source_labels = ["__journal__systemd_unit"]
        target_label  = "unit"
      }
      rule {
        source_labels = ["__journal_syslog_identifier"]
        target_label  = "identifier"
      }
      rule {
        source_labels = ["__journal_priority_keyword"]
        target_label  = "level"
      }
    }

    loki.write "local" {
      endpoint {
        url = "http://127.0.0.1:${toString lokiPort}/loki/api/v1/push"
      }
    }

    loki.source.journal "journal" {
      labels = {
        host = "${config.networking.hostName}",
      }
      forward_to    = [loki.write.local.receiver]
      relabel_rules = loki.relabel.journal.rules
    }

    // Hermes gateway health over OTLP/HTTP. The receiver is tailnet-facing only
    // through `svc:alloy`; pin it to loopback like every other listener.
    //
    // Only metrics are wired. Traces are dropped (there is no Tempo) and OTLP
    // logs are dropped too (the journal already carries logs); what Hermes
    // exports is content-free gateway health, not message text.
    otelcol.receiver.otlp "hermes" {
      http {
        endpoint = "127.0.0.1:${toString alloyOtlpPort}"
      }
      output {
        metrics = [otelcol.exporter.prometheus.hermes.input]
      }
    }

    otelcol.exporter.prometheus "hermes" {
      forward_to = [prometheus.remote_write.local.receiver]
    }

    prometheus.remote_write "local" {
      endpoint {
        url = "http://127.0.0.1:${toString prometheusPort}/api/v1/write"
      }
    }
  '';

  # Loki's local rule store is not a flat directory: it scans
  # <directory>/<tenant>/<namespace> (pkg/ruler/rulestore/local). With
  # `auth_enabled = false` every request runs as the `fake` tenant
  # (pkg/loki/modules.go), and Alloy pushes without an `X-Scope-OrgID`
  # header, so the journal streams live under that tenant too. A file at the
  # top of the directory is silently ignored: the store lists no users, the
  # ruler evaluates nothing, and `GET /loki/api/v1/rules` answers 400.
  #
  # The file holds multiple groups (`liberty-prime-logs` and `hermes-logs`);
  # `destination` names the file for the tenant, not a single group.
  lokiTenant = "fake";
  lokiRules = pkgs.writeTextFile {
    name = "loki-rules";
    destination = "/${lokiTenant}/liberty-prime.yaml";
    text = ''
      groups:
        - name: liberty-prime-logs
          rules:
            - alert: KernelOOMKilled
              expr: sum(count_over_time({host="${config.networking.hostName}", identifier="kernel"} |= "Out of memory"[5m])) > 0
              for: 2m
              labels:
                severity: warning
              annotations:
                summary: "Kernel OOM kill recorded in the journal"
                description: >-
                  The kernel logged an out-of-memory kill. Memory-percentage
                  alerts do not catch the moment of a kill; `journalctl -k`
                  for the victim process.

            - alert: LogPipelineSilent
              expr: absent_over_time({host="${config.networking.hostName}"}[10m]) == 1
              for: 5m
              labels:
                severity: warning
              annotations:
                summary: "No journal entries have reached Loki for 15 minutes"
                description: >-
                  Alloy can run while silently reading nothing (the adm-group
                  failure mode); this is the only alert that notices. Check
                  `systemctl status alloy` and the alloy job in Prometheus.

        - name: hermes-logs
          rules:
            - alert: HermesLogPipelineSilent
              expr: absent_over_time({host="hermes"}[10m]) == 1
              for: 5m
              labels:
                severity: warning
              annotations:
                summary: "No journal entries have reached Loki from hermes for 15 minutes"
                description: >-
                  The hermes Alloy journal pipeline is silent. Check `systemctl status alloy`
                  on hermes and the `svc:loki` path from the VM.
    '';
  };
in
{
  imports = [ ../oidc.nix ];

  options.homelab.observability.alloyConfigFile = lib.mkOption {
    type = lib.types.path;
    readOnly = true;
    default = alloyConfig;
    description = "Store path of the Alloy config, for CI-time `alloy validate`.";
  };

  config = {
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
    # Pocket ID client secret. Grafana reads it through $__file{} below, as the
    # grafana user; a rotated value re-runs the Pocket ID provisioning unit so
    # the two sides agree.
    #
    # Root owns the file and the grafana group gets read access. The reconciler
    # runs as root but with an empty capability bounding set (no
    # CAP_DAC_OVERRIDE), so it cannot read a grafana-owned 0400 file; and
    # Grafana still needs to read it directly.
    sops.secrets."grafana-oidc-client-secret" = lib.mkIf config.homelab.oidc.enable {
      owner = "root";
      group = "grafana";
      mode = "0440";
      restartUnits = [ "grafana.service" "pocket-id-clients.service" ];
    };

    # Alertmanager is a DynamicUser unit, so it cannot reliably read a file
    # owned by a user that only exists while the unit runs. nixpkgs feeds its
    # config through envsubst from `environmentFile` into the unit's private
    # tmpfs instead, and systemd reads the environment file as root.
    sops.secrets."discord-webhook-url" = { };
    # The deadman URL the Watchdog heartbeat pings; delivered the same way.
    sops.secrets."healthchecks-ping-url" = { };
    sops.templates."alertmanager-env" = {
      content = ''
        DISCORD_WEBHOOK=${config.sops.placeholder."discord-webhook-url"}
        HEALTHCHECKS_PING=${config.sops.placeholder."healthchecks-ping-url"}
      '';
      restartUnits = [ "alertmanager.service" ];
    };

    services.prometheus = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = prometheusPort;
      retentionTime = "30d";
      # No first-class option for the size cap.
      extraFlags = [
        "--storage.tsdb.retention.size=8GB"
        # Alloy forwards Hermes OTLP metrics with a remote-write POST; without
        # this the endpoint answers 404/405 and the series never appear.
        "--web.enable-remote-write-receiver"
      ];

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
            {
              targets = [ "hermes.${config.homelab.tailnet.domain}:${toString config.services.prometheus.exporters.node.port}" ];
              labels = { instance = "hermes"; };
            }
          ];
        }
        {
          job_name = "smartctl";
          static_configs = [
            { targets = [ "127.0.0.1:${toString config.services.prometheus.exporters.smartctl.port}" ]; }
          ];
        }
        {
          job_name = "alertmanager";
          static_configs = [ { targets = [ "127.0.0.1:${toString alertmanagerPort}" ]; } ];
        }
        {
          job_name = "loki";
          static_configs = [ { targets = [ "127.0.0.1:${toString lokiPort}" ]; } ];
        }
        {
          job_name = "grafana";
          static_configs = [ { targets = [ "127.0.0.1:${toString grafanaPort}" ]; } ];
        }
        {
          job_name = "alloy";
          static_configs = [ { targets = [ "127.0.0.1:12345" ]; } ];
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

    # The host's only disk is a single SATA SSD with no backup (ADR-0004);
    # SMART health is the earliest warning a dying drive can give. The
    # exporter module defaults to 0.0.0.0 — pin loopback like everything
    # else here. Port defaults to 9633.
    services.prometheus.exporters.smartctl = {
      enable = true;
      listenAddress = "127.0.0.1";
    };

    services.prometheus.alertmanager = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = alertmanagerPort;

      # One instance, so there is nothing to gossip with. Without this, the
      # module sets no --cluster.listen-address and Alertmanager binds its HA
      # cluster port (9094) on 0.0.0.0 — a second, unauthenticated listener that
      # the loopback-only convention would otherwise miss.
      extraFlags = [ "--cluster.listen-address=" ];

      environmentFile = config.sops.templates."alertmanager-env".path;

      # The config contains `$DISCORD_WEBHOOK` and `$HEALTHCHECKS_PING`,
      # which are not URLs until envsubst runs at unit start, so amtool
      # cannot validate it at build time.
      checkConfig = false;

      configuration = {
        route = {
          receiver = "discord";
          group_by = [ "alertname" ];
          group_wait = "30s";
          group_interval = "5m";
          repeat_interval = "4h";
          routes = [
            {
              # The Watchdog heartbeat goes only to the external deadman
              # service: a host that dies takes Prometheus and Alertmanager
              # with it, so the *absence* of this ping is the one signal
              # nothing on this host can emit.
              receiver = "deadman";
              matchers = [ "alertname=\"Watchdog\"" ];
              group_wait = "0s";
              # The Healthchecks check's period is ~1 day; stay below it.
              repeat_interval = "24h";
            }
          ];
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
          {
            name = "deadman";
            webhook_configs = [
              {
                url = "$HEALTHCHECKS_PING";
                # vector(1) never resolves; this receiver only ever fires.
                send_resolved = false;
              }
            ];
          }
        ];
      };
    };

    # Logs: Alloy ships the systemd journal into Loki. Both stay on loopback
    # locally; `svc:loki` is published only so the hermes VM can push its
    # journal here. Grafana still reads through its loopback datasource.
    # Every app here logs to journald, so there is no per-app wiring.
    #
    # Retention is deliberately short: this disk has no backups (ADR-0004) and
    # log volume is the fastest way to fill it. Loki's own module runs
    # `loki -verify-config` at build time, so a bad pipeline fails the rebuild
    # instead of quietly leaving the Logs panel empty.
    services.loki = {
      enable = true;
      dataDir = "/var/lib/loki";
      configuration = {
        auth_enabled = false;
        analytics.reporting_enabled = false;

        server = {
          http_listen_address = "127.0.0.1";
          http_listen_port = lokiPort;
          grpc_listen_address = "127.0.0.1";
          grpc_listen_port = 9095;
        };

        common = {
          instance_addr = "127.0.0.1";
          path_prefix = "/var/lib/loki";
          replication_factor = 1;
          ring.kvstore.store = "inmemory";
          storage.filesystem = {
            chunks_directory = "/var/lib/loki/chunks";
            rules_directory = "/var/lib/loki/rules";
          };
        };

        schema_config.configs = [
          {
            from = "2026-01-01";
            store = "tsdb";
            object_store = "filesystem";
            schema = "v13";
            index = {
              prefix = "index_";
              period = "24h";
            };
          }
        ];

        limits_config = {
          retention_period = "336h"; # 14 days
          reject_old_samples = true;
          reject_old_samples_max_age = "168h";
        };

        compactor = {
          working_directory = "/var/lib/loki/compactor";
          retention_enabled = true;
          delete_request_store = "filesystem";
        };

        # Log-based alerts. Rules live in the store (read-only is fine for the
        # local ruler) so they are declarative with the rest of this module;
        # rule_path is scratch space the ruler writes snapshots to, and
        # alertmanager_url makes the ruler deliver through the same
        # Alertmanager — and Discord receiver — as the metric alerts.
        # `local.directory` must contain the per-tenant directory laid out by
        # `lokiRules` above, not the YAML file directly.
        ruler = {
          rule_path = "/var/lib/loki/rules-temp";
          alertmanager_url = "http://127.0.0.1:${toString alertmanagerPort}";
          storage = {
            type = "local";
            local.directory = "${lokiRules}";
          };
        };
      };
    };

    services.alloy = {
      enable = true;
      extraFlags = [
        # The NixOS alloy module passes no listen flag of its own, so Alloy's
        # UI/metrics port binds wherever upstream defaults it to. Pin it here
        # like every other listener in this repo.
        "--server.http.listen-addr=127.0.0.1:12345"
        # Grafana and Loki have analytics pinned off; Alloy phones home by default.
        "--disable-reporting"
      ];
    };

    # The Alloy config is validated by `checks.alloy-config` (see flake.nix) in
    # CI; by hand run `alloy validate <path>`.

    # The NixOS module puts Alloy in `systemd-journal` only; upstream asks for
    # `adm` as well on distros whose journal files are root:adm.
    systemd.services.alloy.serviceConfig.SupplementaryGroups = lib.mkAfter [ "adm" ];

    environment.etc."alloy/config.alloy".source = alloyConfig;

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
        # Generic OAuth is separate from users.allow_sign_up: local signup
        # stays closed, while Pocket ID logins are allowed to create the
        # Grafana user on first use. auth_url is the public issuer; token and
        # userinfo go to loopback so the exchange does not hairpin through
        # Tailscale Serve.
        "auth.generic_oauth" = lib.mkIf config.homelab.oidc.enable {
          enabled = true;
          name = "Pocket ID";
          allow_sign_up = true;
          client_id = "grafana";
          client_secret = "$__file{${config.sops.secrets."grafana-oidc-client-secret".path}}";
          scopes = "openid email profile";
          auth_url = "${config.homelab.oidc.issuer}/authorize";
          token_url = "${config.homelab.oidc.internalUrl}/api/oidc/token";
          api_url = "${config.homelab.oidc.internalUrl}/api/oidc/userinfo";
          login_attribute_path = "preferred_username";
          email_attribute_path = "email";
          name_attribute_path = "name";
          use_pkce = true;
          role_attribute_path = "'Admin'";
        };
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
          {
            name = "Loki";
            uid = "loki";
            type = "loki";
            access = "proxy";
            url = "http://127.0.0.1:${toString lokiPort}";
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

    # Loki and Alloy keep listening on loopback; these Services exist only so
    # the hermes VM can push ingest across the tailnet. `svc:loki` proxies
    # Loki's HTTP API (3100) and `svc:alloy` proxies the OTLP/HTTP receiver
    # (4318). Neither ingress has authentication: any tailnet member can push.
    homelab.tailscaleServices.loki.port = lokiPort;
    homelab.tailscaleServices.alloy.port = alloyOtlpPort;

    # Provisioned by modules/pocket-id.nix; the admin password stays enabled
    # as break-glass. The first SSO login creates a matching Grafana user
    # (allow_sign_up above), which the role_attribute_path makes an Admin.
    homelab.oidc.clients.grafana = lib.mkIf config.homelab.oidc.enable {
      name = "Grafana";
      callbackUrls = [ "https://grafana.${config.homelab.tailnet.domain}/login/generic_oauth" ];
      launchUrl = "https://grafana.${config.homelab.tailnet.domain}";
      secretFile = config.sops.secrets."grafana-oidc-client-secret".path;
    };
  };
}
