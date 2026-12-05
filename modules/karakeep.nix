{
  config,
  lib,
  ...
}:
let
  cfg = config.homelab.karakeep;
  # Grafana owns Karakeep's default 3000, Gotenberg owns 3001.
  port = 3020;
  browserPort = 9222;
  meiliPort = 7700;

  sso = config.homelab.oidc.enable;
  publicUrl = "https://karakeep.${config.homelab.tailnet.domain}";
  callbackUrl = "${publicUrl}/api/auth/callback/custom";
in
{
  imports = [ ./oidc.nix ];

  options.homelab.karakeep = {
    enable = lib.mkEnableOption "Karakeep, the bookmark-everything app";

    disableSignups = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Close Karakeep's signup page. There is no CLI way to seed the first
        user, so leave this off until that account exists, then enable it in
        the host configuration.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Tagging goes to OpenRouter; embeddings go to the OpenCode Go endpoint.
    # Karakeep calls both through its OpenAI-compatible client, so the
    # variable names say OpenAI even though the providers differ. These are
    # read by systemd as root, so no owner is needed.
    #
    # Both values are placeholders in hosts/liberty-prime/secrets.yaml until
    # real keys are filled in; tagging and embeddings return 401 until then.
    sops.secrets."karakeep-openrouter-api-key" = { };
    sops.secrets."karakeep-opencode-api-key" = { };
    sops.templates."karakeep-api-keys" = {
      content = ''
        OPENAI_API_KEY=${config.sops.placeholder."karakeep-openrouter-api-key"}
        EMBEDDING_OPENAI_API_KEY=${config.sops.placeholder."karakeep-opencode-api-key"}
      '';
      restartUnits = [
        "karakeep-web.service"
        "karakeep-workers.service"
      ];
    };

    # OIDC settings live in their own file (the app merges every
    # EnvironmentFile) so the Pocket ID client secret never enters the Nix
    # store. Rotation restarts the Pocket ID provisioning unit through the
    # secret's restartUnits.
    sops.secrets."karakeep-oidc-client-secret" = lib.mkIf sso {
      restartUnits = [ "pocket-id-clients.service" ];
    };
    sops.templates."karakeep-oidc-env" = lib.mkIf sso {
      content = ''
        OAUTH_CLIENT_ID=karakeep
        OAUTH_CLIENT_SECRET=${config.sops.placeholder."karakeep-oidc-client-secret"}
        OAUTH_WELLKNOWN_URL=${config.homelab.oidc.issuer}/.well-known/openid-configuration
        OAUTH_PROVIDER_NAME="Pocket ID"
        OAUTH_SCOPE="openid email profile"
        OAUTH_ALLOW_DANGEROUS_EMAIL_ACCOUNT_LINKING=true
      '';
      restartUnits = [ "karakeep-web.service" ];
    };

    services.karakeep = {
      enable = true;
      environmentFile = config.sops.templates."karakeep-api-keys".path;

      # Chromium is a separate sandboxed unit on 127.0.0.1:9222, used for
      # JS-rendered crawls and screenshots. Set enable = false to drop it and
      # fall back to plain HTTP crawling.
      browser = {
        enable = true;
        port = browserPort;
      };

      extraEnvironment = {
        PORT = toString port;

        # The Next.js standalone server defaults to 0.0.0.0. tailscale0 is a
        # trusted interface here, so without this the app would be reachable
        # over the tailnet in plain HTTP, outside its Tailscale Service.
        HOSTNAME = "127.0.0.1";

        NEXTAUTH_URL = "https://karakeep.${config.homelab.tailnet.domain}";

        # SQLite is the only database this package supports: its drizzle
        # config hardcodes the sqlite dialect, so this app does not join the
        # shared PostgreSQL like Miniflux and Paperless do.
        DB_WAL_MODE = "true";

        LOG_LEVEL = "info";
        DISABLE_NEW_RELEASE_CHECK = "true";

        OPENAI_BASE_URL = "https://openrouter.ai/api/v1";
        INFERENCE_TEXT_MODEL = "deepseek/deepseek-v4.1-flash-1017";
        INFERENCE_IMAGE_MODEL = "deepseek/deepseek-v4.1-flash-1017";
        INFERENCE_OUTPUT_SCHEMA = "structured";
        INFERENCE_ENABLE_AUTO_TAGGING = "true";
        INFERENCE_ENABLE_AUTO_SUMMARIZATION = "false";

        EMBEDDING_OPENAI_BASE_URL = "https://opencode.ai/inference/go/openai/v1";
        EMBEDDING_TEXT_MODEL = "qwen3-embedding-8b";
        # Qwen3-Embedding-8B's native width. Karakeep caps embedded text at
        # ~3.8k characters, so this is ~16 KB per bookmark in Meilisearch.
        EMBEDDING_DIMENSIONS = "4096";
        EMBEDDING_ENABLE_AUTO_INDEXING = "true";
      }
      // lib.optionalAttrs cfg.disableSignups {
        DISABLE_SIGNUPS = "true";
      };
    };

    # The API-key file and the OIDC file are separate; serviceConfig merges
    # every EnvironmentFile definition into the unit.
    systemd.services.karakeep-web.serviceConfig.EnvironmentFile = lib.mkIf sso [
      config.sops.templates."karakeep-oidc-env".path
    ];

    # Enabled by the Karakeep module. Loopback is its default, but pin both
    # the address and the port so it is explicit in the listener map. It runs
    # without a master key, so it trusts any caller on loopback: Karakeep is
    # the only client and the host is single-user.
    services.meilisearch = {
      listenAddress = "127.0.0.1";
      listenPort = meiliPort;
      settings.no_analytics = true;
    };

    homelab.tailscaleServices.karakeep.port = port;

    # Provisioned by modules/pocket-id.nix. The existing local account is
    # linked by email, which is why OAUTH_ALLOW_DANGEROUS_EMAIL_ACCOUNT_LINKING
    # is required while DISABLE_SIGNUPS is on: without it the first SSO login
    # would be refused instead of attached to the existing user.
    homelab.oidc.clients.karakeep = lib.mkIf sso {
      name = "Karakeep";
      callbackUrls = [ callbackUrl ];
      launchUrl = publicUrl;
      secretFile = config.sops.secrets."karakeep-oidc-client-secret".path;
    };
  };
}
