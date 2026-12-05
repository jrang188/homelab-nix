{ pkgs, sops-nix, ... }:
pkgs.testers.nixosTest {
  name = "pocket-id-sso";

  nodes.machine =
    { lib, config, ... }:
    {
      imports = [
        sops-nix.nixosModules.sops
        # The tailscaleServices option pocket-id.nix assigns to; deliberately
        # NOT modules/tailscale.nix (that would enable the tailscale daemon).
        ../../modules/tailscale-serve.nix
        ../../modules/pocket-id.nix
      ];

      # pocket-id.nix builds APP_URL from the tailnet domain; declare it
      # without pulling in the tailscale module.
      options.homelab.tailnet.domain = lib.mkOption { type = lib.types.str; };

      config = {
        networking.hostName = "liberty-prime-test";
        homelab.tailnet.domain = "test.ts.net";

        # Test-only key/file, same pattern as the other VM tests.
        sops.age.sshKeyPaths = lib.mkForce [ ];
        sops.age.keyFile = "/etc/test-age-key.txt";
        sops.defaultSopsFile = lib.mkForce ./fixtures/secrets.yaml;
        environment.etc."test-age-key.txt".source = ./fixtures/test-age-key.txt;

        # There is no tailscale daemon in this VM, so keep the advertise unit
        # from starting (and failing) at all.
        systemd.services.tailscale-serve-services.wantedBy = lib.mkForce [ ];

        homelab.pocketId.enable = true;

        # A client definition is enough to exercise the provisioning unit; the
        # app modules are not imported here.
        sops.secrets."test-oidc-client-secret" = { };
        homelab.oidc.clients.test = {
          name = "Test Client";
          callbackUrls = [ "https://test.test.ts.net/callback" ];
          launchUrl = "https://test.test.ts.net";
          secretFile = config.sops.secrets."test-oidc-client-secret".path;
        };

        environment.systemPackages = [
          pkgs.curl
          pkgs.jq
        ];

        virtualisation.memorySize = 2048;
      };
    };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("pocket-id.service")

    # The static API key works without a passkey user, and the oneshot creates
    # the client from homelab.oidc.clients.
    machine.wait_until_succeeds(
        "curl -fsS -H 'X-API-KEY: test-static-api-key' "
        "http://127.0.0.1:1411/api/oidc/clients/test | grep -q '\"id\":\"test\"'"
    )

    # A confidential client must have a secret; the value is not readable
    # back from Pocket ID, so the count is the useful assertion.
    secret_count = machine.succeed(
        "curl -fsS -H 'X-API-KEY: test-static-api-key' "
        "http://127.0.0.1:1411/api/oidc/clients/test/secrets | jq length"
    ).strip()
    assert int(secret_count) >= 1, f"expected a client secret, got {secret_count!r}"

    # The second run is the important one: the client already exists, so this
    # exercises the update path and asserts the secret is neither duplicated
    # nor rotated. A reconciler that only works on a fresh database is not a
    # reconciler.
    machine.wait_until_succeeds(
        "systemctl show -p ActiveState --value pocket-id-clients "
        "| grep -Eq '^(active|failed)$'"
    )
    assert (
        machine.succeed("systemctl show -p Result --value pocket-id-clients").strip()
        == "success"
    ), "initial pocket-id-clients run failed"
    machine.succeed("systemctl restart pocket-id-clients")
    machine.wait_until_succeeds(
        "curl -fsS -H 'X-API-KEY: test-static-api-key' "
        "http://127.0.0.1:1411/api/oidc/clients/test | grep -q '\"id\":\"test\"'"
    )
    secret_count_again = machine.succeed(
        "curl -fsS -H 'X-API-KEY: test-static-api-key' "
        "http://127.0.0.1:1411/api/oidc/clients/test/secrets | jq length"
    ).strip()
    assert int(secret_count_again) == int(secret_count), (
        f"second run changed the secret count: {secret_count} -> {secret_count_again}"
    )

    # Activation gate: a secret declared but absent from the fixture, or any
    # unit that failed to start, is what eval-only checks miss.
    machine.succeed(
        "if systemctl --failed --no-legend | grep -q .; then systemctl --failed; exit 1; fi"
    )
  '';
}
