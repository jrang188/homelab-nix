# modules/

## Responsibility

One file per concern, imported by the host or by an app module. App modules
own everything about an app: the NixOS service config, the loopback port, the
secrets it needs, and the `homelab.tailscaleServices` entry that publishes it.
Shared plumbing (tailnet join, Service advertisement, PostgreSQL) lives beside
them rather than in the host file, so a second host gets the same behaviour by
importing the same modules.

## Module inventory

| File | Responsibility | Listens | Secrets it declares | `svc:` |
|---|---|---|---|---|
| `auto-upgrade.nix` | `system.autoUpgrade`: pulls the CI-published branch every 15 minutes and limits automatic reboots to 03:00–05:00 local time. | — | — | — |
| `tailscale.nix` | Joins the tailnet with a sops auth key, `--hostname=` and `tag:homelab`; exposes `homelab.tailnet.domain`. | tailscaled | — (uses `tailscale-authkey`) | — |
| `tailscale-serve.nix` | Option `homelab.tailscaleServices.<name>.port` → one unit running `tailscale serve --service=svc:<name> --https=443 http://127.0.0.1:<port>` for every entry, sequentially (they share one serve config). | — | — | all |
| `postgres.nix` | The single shared PostgreSQL (`postgresql_17`, loopback TCP only); apps add their own role and database via `createLocally`/`ensureDatabases`. | 5432 | — | — |
| `secrets.nix` | sops defaults: host key path, default sops file, plus `tailscale-authkey`. | — | `tailscale-authkey` | — |
| `miniflux.nix` | RSS reader. `ADMIN_USERNAME`/`ADMIN_PASSWORD` via a sops template (break-glass), `BASE_URL` from the tailnet domain, shared DB, native `/metrics` on its loopback listener contributed as a Prometheus scrape job. OIDC login through Pocket ID; accounts are linked by subject, not username, with automatic user creation disabled. | 8080 | `miniflux-admin-user`, `miniflux-admin-password`, `miniflux-oidc-client-secret` | `miniflux` |
| `paperless.nix` | Document archive. PostgreSQL via the shared server, `domain` for absolute URLs, superuser password through `LoadCredential`, Tika + Gotenberg for office/e-mail imports. `PAPERLESS_OCR_LANGUAGE` is deliberately unset: any value makes the NixOS module narrow tesseract's `enableLanguages`, which changes tesseract/ocrmypdf/paperless-ngx and forces local builds; the default (`null`) keeps the full tessdata set and Hydra's cached closure. OIDC login through Pocket ID; social auto-signup and social signups are disabled, so the local account is linked from My Profile. | 28981, 3001 (Gotenberg), 9998 (Tika) | `paperless-admin-password`, `paperless-oidc-client-secret` | `paperless` |
| `oidc.nix` | Shared SSO registry: `homelab.oidc.enable`, the public `issuer`, the loopback `internalUrl`, and `clients.<id>` (name, callback URLs, launch URL, secret file, public/PKCE/consent flags). Apps declare their client here; `pocket-id.nix` consumes it. A confidential client must set `secretFile`. | — | — | — |
| `pocket-id.nix` | Passkey OIDC provider and SSO issuer. SQLite in `/var/lib/pocket-id`, `HOST`/`ACTORS_HOST` pinned to loopback, `TRUST_PROXY` for Serve, `INTERNAL_APP_URL` pointed at loopback so discovery stays public while token/userinfo/JWKS traffic stays local. Encryption key and the admin API key as systemd credentials; runs `pocket-id-clients.service` to reconcile `homelab.oidc.clients`. | 1411 (TCP), 1414/udp (actors) | `pocket-id-encryption-key`, `pocket-id-static-api-key` | `pocket-id` |
| `pocket-id-clients.sh` | Reconciler run by `pocket-id-clients.service`: reads `homelab.oidc.clients` and the `*-oidc-client-secret` files as root, PUTs existing clients, creates missing ones on 404, and rotates a client's Pocket ID secret when the sops value changes (SHA-256 state in `/var/lib/pocket-id-clients`, old secrets deleted). Secret files must be root-owned; an app that reads its own file uses `group = "<app>"`, mode `0440`. Wrapped in `pkgs.writeShellApplication`, so shellcheck runs at build. | — | — | — |
| `glance.nix` | Feed dashboard. sops-held cookie signing key and admin password rendered into `/run/glance/glance.yaml`; server stats, service shortcuts and GitHub releases. | 8090 | `glance-auth-secret`, `glance-admin-password` | `glance` |
| `karakeep.nix` | Bookmark manager. SQLite in `/var/lib/karakeep`, Next.js `HOSTNAME` pinned to loopback, Meilisearch + headless Chromium, OpenRouter tagging and OpenCode Go/Qwen embeddings through a sops env template. OIDC login through Pocket ID; `disableSignups` optionally closes signups (true on this host), existing account linked by matching email. | 3020, 7700, 9222 | `karakeep-openrouter-api-key`, `karakeep-opencode-api-key`, `karakeep-oidc-client-secret` | `karakeep` |
| `observability/default.nix` | Prometheus + node_exporter + smartctl exporter + Alertmanager, Grafana with provisioned datasources/dashboards, Loki + Alloy for logs, the Loki ruler's log-based alerts delivered through Alertmanager, and the always-firing Watchdog heartbeat routed to an external deadman service. Also ingests hermes: its node_exporter in the `node` job, its journal through `svc:loki`, and its gateway OTLP metrics through `svc:alloy` → Alloy → Prometheus remote write. Grafana SSO through Pocket ID (generic OAuth; `role_attribute_path` maps the SSO user to org Admin, local `admin` stays break-glass). | see table below | `grafana-secret-key`, `grafana-admin-password`, `grafana-oidc-client-secret`, `discord-webhook-url`, `healthchecks-ping-url` | `grafana`, `loki`, `alloy` |
| `observability/alerts.yml` | Prometheus alert rules. | — | — | — |
| `observability/dashboards/liberty-prime.json` | Provisioned dashboard, read by Grafana's file provider with UI updates/deletion disabled. | — | — | — |
| `observability/dashboards/hermes.json` | Provisioned hermes dashboard: gateway health, memory pressure, previous exit, node CPU/memory/disk, and journal logs. | — | — | — |

## Live listener map

Everything below is `127.0.0.1` (or `[::ffff:127.0.0.1]` for Tika) on purpose.

| Port | Process | Module |
|---|---|---|
| 1411 | pocket-id | `pocket-id.nix` |
| 1414/udp | pocket-id (actor listener) | `pocket-id.nix` |
| 3000 | grafana | `observability` |
| 3001 | gotenberg | `paperless.nix` |
| 3020 | karakeep-web | `karakeep.nix` |
| 3100 / 9095 | loki (http / grpc) | `observability` |
| 4318 | alloy (OTLP HTTP receiver) | `observability` |
| 5432 | postgres | `postgres.nix` |
| 7700 | meilisearch | `karakeep.nix` |
| 8080 | miniflux | `miniflux.nix` |
| 8090 | glance | `glance.nix` |
| 9090 | prometheus | `observability` |
| 9093 | alertmanager (web) | `observability` |
| 9100 | node_exporter | `observability` |
| 9222 | karakeep-browser | `karakeep.nix` |
| 9633 | smartctl exporter | `observability` |
| 9998 | tika | `paperless.nix` |
| 12345 | alloy (own UI/metrics) | `observability` |
| 28981 | paperless (granian) | `paperless.nix` |

Prometheus runs with `--web.enable-remote-write-receiver`, and Alloy's OTLP
receiver converts hermes gateway metrics into Prometheus remote write on
127.0.0.1:9090; Loki (3100) and Alloy (4318) are published as `svc:` objects
only so the hermes VM can push to them.

## Conventions

- **Options, not ad-hoc config.** Each app exposes `homelab.<app>.enable` and
  is configured through the `homelab.<app>.*` namespace (for example
  `homelab.miniflux.baseUrl` and `homelab.karakeep.disableSignups`), not with
  ad-hoc settings in the host file. Grafana is enabled by importing
  `modules/observability` and has no separate `.enable`.
- **The port is a `let` binding**, used both for the service and for
  `homelab.tailscaleServices.<app>.port` — never written twice.
- **Bind loopback explicitly.** NixOS modules often default to `0.0.0.0`
  (Pocket ID's `HOST`, Alertmanager's cluster port, Karakeep's Next.js
  `HOSTNAME`); with `tailscale0` trusted that means plain-HTTP exposure on the
  tailnet. Alertmanager's gossip listener is disabled for exactly this reason.
- **Watch for second listeners.** Pocket ID has a UDP actor port (1414),
  Alertmanager has a cluster port, Tika is Java and binds dual-stack. A port
  sweep after adding an app is part of the work, not a nicety.
- **Secrets are declared in the consuming module**, targeting the user that
  needs them (`owner`) or root when systemd reads the file via
  `LoadCredential`/`EnvironmentFile`. The one exception is
  `tailscale-authkey`, declared in `secrets.nix` and consumed by
  `tailscale.nix`.
- **SSO is gated by `homelab.oidc.enable`**, which `pocket-id.nix` defaults on
  when Pocket ID is enabled. An app declares a client;
  `pocket-id-clients` reconciles it into Pocket ID from the sops-held secret.
  Local passwords stay enabled everywhere as break-glass.
- **Ports are chosen to avoid collisions with the shared stack** — Gotenberg
  defaults to 3000, which Grafana already owns, so it is moved rather than
  Grafana.
