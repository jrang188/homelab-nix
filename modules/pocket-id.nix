{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homelab.pocketId;
  port = 1411; # upstream default

  clientsFile = pkgs.writeText "pocket-id-clients.json" (
    builtins.toJSON (
      lib.mapAttrsToList (id: client: client // { inherit id; }) config.homelab.oidc.clients
    )
  );

  provisioningScript = pkgs.writeShellApplication {
    name = "pocket-id-clients";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      jq
    ];
    text = builtins.readFile ./pocket-id-clients.sh;
  };
in
{
  imports = [ ./oidc.nix ];

  options.homelab.pocketId = {
    enable = lib.mkEnableOption "Pocket ID, the passkey OIDC provider";
  };

  config = lib.mkIf cfg.enable {
    homelab.oidc.enable = lib.mkDefault true;
    homelab.oidc.internalUrl = lib.mkDefault "http://127.0.0.1:${toString port}";

    # The reconciler runs as root with an empty capability bounding set, so it
    # cannot read a secret file owned by another user. Catch that at evaluation
    # instead of letting the unit crash-loop on activation.
    assertions = lib.mapAttrsToList (
      id: client:
      let
        sopsSecrets = lib.filter (secret: secret.path == client.secretFile) (
          lib.attrValues config.sops.secrets
        );
        # sops-nix leaves owner null for the default, which installs as root.
        rootReadable =
          sopsSecrets == [ ]
          || lib.any (secret: secret.owner == "root" || secret.owner == null) sopsSecrets;
      in
      {
        assertion = client.isPublic || client.secretFile == null || rootReadable;
        message = ''
          homelab.oidc.clients.${id}: the client secret must be readable by
          pocket-id-clients.service, which runs as root without CAP_DAC_OVERRIDE.
          Set owner = "root" on the sops secret (use group = "<app>" and
          mode = "0440" when the app also reads the file directly).
        '';
      }
    ) config.homelab.oidc.clients;

    # Base64 key that encrypts the stored signing material. Losing it means
    # every OIDC client has to be re-registered, and there are no backups
    # (ADR-0004), so treat it like the host's own SSH key.
    sops.secrets."pocket-id-encryption-key" = { };

    # Admin API key used by the client-provisioning unit below. It is a
    # long-lived admin credential, so it lives in sops and is only exposed to
    # the two units that need it.
    sops.secrets."pocket-id-static-api-key" = {
      restartUnits = [
        "pocket-id.service"
        "pocket-id-clients.service"
      ];
    };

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
        # Keep the issuer public (APP_URL) but point the server-side token,
        # userinfo and JWKS endpoints at loopback. Apps still fetch discovery
        # over the public URL, so the issuer and redirects remain correct.
        INTERNAL_APP_URL = "http://127.0.0.1:${toString port}";
      };

      # Loaded as systemd credentials, so root reads the file.
      credentials = {
        ENCRYPTION_KEY = config.sops.secrets."pocket-id-encryption-key".path;
        STATIC_API_KEY = config.sops.secrets."pocket-id-static-api-key".path;
      };
    };

    # Reconciles the OIDC clients declared in homelab.oidc.clients with the
    # Pocket ID API. It is a oneshot because the API is the only place to
    # write clients; there is no NixOS option for them. The static API key
    # makes this independent of the first passkey user.
    systemd.services.pocket-id-clients = {
      description = "Provision Pocket ID OIDC clients";
      wantedBy = [ "multi-user.target" ];
      after = [ "pocket-id.service" ];
      wants = [ "pocket-id.service" ];
      restartTriggers = [ clientsFile ];

      serviceConfig = {
        Type = "oneshot";
        # Stay active so sops-nix's systemd activation path can try-restart
        # the unit on a secret change; an inactive oneshot is a no-op there.
        RemainAfterExit = true;
        ExecStart = lib.getExe provisioningScript;
        StateDirectory = "pocket-id-clients";
        StateDirectoryMode = "0700";
        Environment = [
          "POCKET_ID_CLIENTS_FILE=${clientsFile}"
          "POCKET_ID_API_URL=http://127.0.0.1:${toString port}"
          "POCKET_ID_API_KEY_FILE=${config.sops.secrets."pocket-id-static-api-key".path}"
        ];
        Restart = "on-failure";
        RestartSec = "2s";
        TimeoutStartSec = "120s";

        # Hardening
        AmbientCapabilities = "";
        CapabilityBoundingSet = "";
        DeviceAllow = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        ProcSubset = "pid";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
        ];
        UMask = "0077";
      };
    };

    homelab.tailscaleServices.pocket-id.port = port;

    # Until the first admin passkey is registered the app serves an open
    # /setup page, and the ACL grant for tag:homelab-svc covers every member.
    # Claim it straight after the first start.
  };
}
