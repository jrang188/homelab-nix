{ pkgs, sops-nix, disko }:
pkgs.testers.nixosTest {
  name = "observability";

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        sops-nix.nixosModules.sops
        # The tailscaleServices option the observability module assigns to;
        # deliberately NOT modules/tailscale.nix (that would enable the
        # tailscale daemon and its authkey wiring).
        ../../modules/tailscale-serve.nix
        ../../modules/observability
        # Declares the option the observability module reads for Grafana's
        # root_url, without importing the tailscale module.
        {
          options.homelab.tailnet.domain = lib.mkOption { type = lib.types.str; };
          config.homelab.tailnet.domain = "test.ts.net";
        }
      ];

      # Feeds the journal `host` label in the Alloy config and the Loki
      # ruler expressions.
      networking.hostName = "liberty-prime-test";

      # Test-only key/file, same pattern as secrets-decrypt.nix. The fixture
      # carries dummies for every observability secret as well, so a secret
      # declared by the module and missing from the fixture fails here (at
      # activation) rather than on the host.
      sops.age.sshKeyPaths = lib.mkForce [ ];
      sops.age.keyFile = "/etc/test-age-key.txt";
      sops.defaultSopsFile = lib.mkForce ./fixtures/secrets.yaml;
      environment.etc."test-age-key.txt".source = ./fixtures/test-age-key.txt;

      # The observability module registers svc:grafana, which makes
      # tailscale-serve.nix create its advertise unit; there is no tailscale
      # daemon in this VM, so keep it from starting (and failing) at all.
      systemd.services.tailscale-serve-services.wantedBy = lib.mkForce [ ];

      virtualisation.memorySize = 2048;
    };

  testScript = ''
    import json
    import shlex
    import time

    machine.wait_for_unit("multi-user.target")

    # -- Grafana ------------------------------------------------------------
    # Serving at all proves both sops secrets reached the grafana user (the
    # unit reads secret_key/admin_password through $__file{} at startup and
    # dies on an unreadable file). The dashboard fetch then proves the file
    # provider found ./dashboards and Grafana accepted the model.
    machine.wait_for_unit("grafana.service")
    machine.wait_until_succeeds("curl -fsS http://127.0.0.1:3000/api/health | grep -q database")

    machine.wait_until_succeeds(
        "curl -fsS -u admin:test-grafana-admin-password "
        "http://127.0.0.1:3000/api/dashboards/uid/liberty-prime "
        "| grep -q liberty-prime"
    )
    dashboard = machine.succeed(
        "curl -fsS -u admin:test-grafana-admin-password "
        "http://127.0.0.1:3000/api/dashboards/uid/liberty-prime"
    )
    # Grafana re-serialises the provisioned model before serving it, so the
    # JSON spacing here is not the file's. Assert on the parsed shape rather
    # than grepping for an exact byte sequence.
    assert '"uid":"liberty-prime"' in dashboard or '"uid": "liberty-prime"' in dashboard, (
        f"dashboard uid/liberty-prime missing from response: {dashboard[:400]}"
    )
    # Two panel titles that only exist in the current dashboard revision, so a
    # stale-but-parseable JSON in ./dashboards is not mistaken for a working
    # provisioning path.
    for panel in ("Pressure (PSI)", "Journal logs"):
        assert panel in dashboard, f"dashboard is missing the {panel!r} panel: {dashboard[:400]}"

    # Adding a second host to the `node` job silently un-scopes every panel
    # that assumed node_* meant this host: node_load1 returns both series and
    # CPU busy averages them. Liberty panels must name its own exporter.
    parsed_dashboard = json.loads(dashboard)
    for panel in parsed_dashboard["dashboard"]["panels"]:
        for target in panel.get("targets", []):
            expr = target.get("expr", "")
            assert "node_" not in expr or "instance=" in expr, (
                f"liberty-prime panel {panel['title']!r} is not host-scoped: {expr}"
            )

    # The hermes dashboard is a separate file served by the same provider; its
    # panels only exist if that file was provisioned too.
    machine.wait_until_succeeds(
        "curl -fsS -u admin:test-grafana-admin-password "
        "http://127.0.0.1:3000/api/dashboards/uid/hermes "
        "| grep -q hermes"
    )
    hermes_dashboard = machine.succeed(
        "curl -fsS -u admin:test-grafana-admin-password "
        "http://127.0.0.1:3000/api/dashboards/uid/hermes"
    )
    for panel in ("Gateway up", "Journal logs"):
        assert panel in hermes_dashboard, (
            f"hermes dashboard is missing the {panel!r} panel: {hermes_dashboard[:400]}"
        )
    # Same rule in reverse: node_* panels here must be scoped to hermes, or a
    # third host would blend into its CPU/memory/disk numbers.
    parsed_hermes = json.loads(hermes_dashboard)
    for panel in parsed_hermes["dashboard"]["panels"]:
        for target in panel.get("targets", []):
            expr = target.get("expr", "")
            if "node_" in expr:
                assert 'instance="hermes"' in expr, (
                    f"hermes panel {panel['title']!r} is not scoped to hermes: {expr}"
                )

    # -- Prometheus ---------------------------------------------------------
    # `up{job="node"}` is the one series that depends on the whole chain:
    # node_exporter listening on loopback and the scrape config matching it.
    # The first scrape can land after the unit is active, so retry.
    machine.wait_for_unit("prometheus.service")
    machine.wait_until_succeeds(
        "curl -fsS --get --data-urlencode 'query=up{job=\"node\"}' "
        "http://127.0.0.1:9090/api/v1/query | grep -q '\"1\"'"
    )

    # Rules are loaded from alerts.yml; SmartHealthFailed and the alert on
    # alertmanager's own delivery failures are the newest additions and the
    # ones a stale ruleFiles entry would lose. The Hermes rules are newest of
    # all and cover the OTLP-fed gateway metrics.
    for alert in (
        "PrometheusAlertDeliveryFailing",
        "SmartHealthFailed",
        "HermesGatewayDown",
        "HermesGatewaySilent",
        "HermesPlatformDown",
        "HermesPreviousExitOOM",
        "HermesMemoryPressureCritical",
    ):
        machine.wait_until_succeeds(
            f"curl -fsS http://127.0.0.1:9090/api/v1/rules | grep -q {alert}"
        )

    # -- Alertmanager -------------------------------------------------------
    # The config is not valid YAML until envsubst replaces $DISCORD_WEBHOOK,
    # so it is only checked at unit start (checkConfig = false). Status
    # echoing a `discord` receiver means the template was substituted and the
    # file parsed, which no build-time check can tell us.
    machine.wait_for_unit("alertmanager.service")
    machine.wait_until_succeeds("curl -fsS http://127.0.0.1:9093/-/ready")
    machine.succeed("curl -fsS http://127.0.0.1:9093/api/v2/status | grep -q discord")

    # -- Loki: direct write/read round-trip --------------------------------
    # Bypasses Alloy on purpose: if this passes and the journal path below
    # does not, the fault is in Alloy's config, not in Loki.
    ts = time.time_ns()
    payload = {
        "streams": [
            {
                "stream": {"host": "liberty-prime-test", "unit": "vmtest.service"},
                "values": [[str(ts), "synthetic vm test line"]],
            }
        ]
    }
    machine.succeed(
        "curl -fsS -X POST -H 'Content-Type: application/json' "
        f"http://127.0.0.1:3100/loki/api/v1/push -d {shlex.quote(json.dumps(payload))}"
    )
    machine.wait_until_succeeds(
        "curl -fsS --get "
        "--data-urlencode 'query={host=\"liberty-prime-test\", unit=\"vmtest.service\"}' "
        f"--data-urlencode 'start={ts - 60_000_000_000}' "
        f"--data-urlencode 'end={ts + 600_000_000_000}' "
        "--data-urlencode 'limit=10' "
        "http://127.0.0.1:3100/loki/api/v1/query_range | grep -q 'synthetic vm test line'"
    )

    # -- Alloy: journal into Loki, with the promoted labels ----------------
    # The line counter first proves Alloy is reading the journal at all (the
    # adm/systemd-journal group failure is silent: the component runs and
    # reads nothing). Then a probe entry, because boot chatter alone is a
    # flaky way to prove relabeling: a transient unit's stdout lands in the
    # journal with __journal__systemd_unit set, and Alloy drops every
    # __journal_* field before the write unless a relabel rule promotes it.
    # So a stream that matches on a `unit` label can only exist if the
    # relabel rules landed; without them this query returns an empty result
    # set and the per-app LogQL queries (and KernelOOMKilled) silently never
    # fire.
    machine.wait_for_unit("alloy.service")
    # Alloy annotates every component metric with component_id/component_path
    # labels, so the exposition line is
    # `...total{component_id="...",component_path="/"} 42` — the label block
    # must be optional in the pattern or the grep never matches (the
    # journal tailer can be perfectly healthy and the CI run still hangs to
    # the 900s timeout on a zero-match).
    machine.wait_until_succeeds(
        "curl -fsS http://127.0.0.1:12345/metrics "
        "| grep -E 'loki_source_journal_target_lines_total([{][^}]*[}])? [1-9]'"
    )
    machine.succeed("systemd-run --unit=vmtest-probe --wait --collect echo alloy-relabel-probe")
    probe_ts = time.time_ns()
    machine.wait_until_succeeds(
        "curl -fsS --get "
        "--data-urlencode 'query={host=\"liberty-prime-test\", unit=\"vmtest-probe.service\"}' "
        f"--data-urlencode 'start={probe_ts - 60_000_000_000}' "
        f"--data-urlencode 'end={probe_ts + 600_000_000_000}' "
        "http://127.0.0.1:3100/loki/api/v1/query_range | grep -q alloy-relabel-probe"
    )

    # -- Alloy OTLP -> Prometheus remote write -----------------------------
    # Exercises the whole new path: OTLP/HTTP receiver ->
    # otelcol.exporter.prometheus -> prometheus.remote_write -> Prometheus.
    # This is why Prometheus needs --web.enable-remote-write-receiver; without
    # it the remote-write POST is answered with 404/405 and the series never
    # appear.
    machine.wait_for_open_port(4318)
    otlp_ts = time.time_ns()
    otlp_payload = {
        "resourceMetrics": [{
            "resource": {"attributes": [
                {"key": "service.name", "value": {"stringValue": "hermes-gateway"}},
                {"key": "service.instance.id", "value": {"stringValue": "vmtest"}},
            ]},
            "scopeMetrics": [{
                "scope": {"name": "vmtest", "version": "1.0.0"},
                "metrics": [{
                    "name": "hermes.gateway.up",
                    "gauge": {"dataPoints": [{
                        "timeUnixNano": str(otlp_ts),
                        "asInt": "1",
                    }]},
                }],
            }],
        }],
    }
    machine.succeed(
        "curl -fsS -X POST -H 'Content-Type: application/json' "
        f"http://127.0.0.1:4318/v1/metrics -d {shlex.quote(json.dumps(otlp_payload))}"
    )
    machine.wait_until_succeeds(
        "curl -fsS --get --data-urlencode 'query=hermes_gateway_up' "
        "http://127.0.0.1:9090/api/v1/query | grep -q '\"1\"'"
    )

    # -- Loki ruler --------------------------------------------------------
    # Rules are read from the store path at startup; a broken directory or an
    # unparseable expression leaves the ruler empty without failing the unit.
    # The local store only scans <directory>/<tenant>/, and with auth
    # disabled the tenant is `fake` — a YAML file at the top of the directory
    # loads nothing and this endpoint answers 400, so this is the check that
    # pins the layout.
    machine.succeed("curl -fsS http://127.0.0.1:3100/loki/api/v1/rules | grep -q KernelOOMKilled")
    machine.succeed(
        "curl -fsS http://127.0.0.1:3100/loki/api/v1/rules | grep -q HermesLogPipelineSilent"
    )

    # -- smartctl exporter -------------------------------------------------
    # QEMU disks are virtio and expose no SMART data, so there is nothing to
    # assert about device metrics. The unit is Type=simple (it starts an HTTP
    # server and scans on an interval), so it stays active regardless of what
    # the scan finds; the Prometheus-side check is the part that matters:
    # the scrape config points at 9633 and the exporter answers it.
    machine.wait_for_unit("prometheus-smartctl-exporter.service")
    machine.wait_until_succeeds(
        "curl -fsS --get --data-urlencode 'query=up{job=\"smartctl\"}' "
        "http://127.0.0.1:9090/api/v1/query | grep -q '\"1\"'"
    )

    # -- Activation gate ---------------------------------------------------
    # Last on purpose: a secret declared but absent from the fixture, or any
    # unit that failed to start, is exactly the class of breakage AGENTS.md
    # says eval-only checks miss. Earlier asserts pinpoint the culprit;
    # this one catches everything else.
    machine.succeed(
        "if systemctl --failed --no-legend | grep -q .; then systemctl --failed; exit 1; fi"
    )
  '';
}
