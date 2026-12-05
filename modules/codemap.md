# modules/

## Responsibility

One file per concern, imported by `hosts/<name>/configuration.nix`. App modules
own everything about an app: the NixOS service config, the loopback port, the
secrets it needs, and the `homelab.tailscaleServices` entry that publishes it.
Shared plumbing (tailnet join, Service advertisement, PostgreSQL) lives beside
them rather than in the host file, so a second host gets the same behaviour by
importing the same modules.

## Module inventory

| File | Responsibility | Listens | Secrets it declares | `svc:` |
|---|---|---|---|---|
| `auto-upgrade.nix` | `system.autoUpgrade`: pulls the CI-published branch every 15 minutes and limits automatic reboots to 03:00–05:00 local time. | — | — | — |
| `tailscale.nix` | Joins the tailnet with a sops auth key, `--hostname=` and `tag:homelab`; exposes `homelab.tailnet.domain`. | tailscaled | `tailscale-authkey` | — |
| `tailscale-serve.nix` | Option `homelab.tailscaleServices.<name>.port` → one unit running `tailscale serve --service=svc:<name> --https=443 http://127.0.0.1:<port>` for every entry, sequentially (they share one serve config). | — | — | all |
| `postgres.nix` | The single shared PostgreSQL (`postgresql_17`, loopback TCP only); apps add their own role and database via `createLocally`/`ensureDatabases`. | 5432 | — | — |
| `secrets.nix` | sops defaults: host key path, default sops file, plus `tailscale-authkey`. | — | `tailscale-authkey` | — |
| `miniflux.nix` | RSS reader. `ADMIN_USERNAME`/`ADMIN_PASSWORD` via a sops template, `BASE_URL` from the tailnet domain, shared DB, native `/metrics` on its loopback listener contributed as a Prometheus scrape job. | 8080 | `miniflux-admin-user`, `miniflux-admin-password` | `miniflux` |
| `paperless.nix` | Document archive. PostgreSQL via the shared server, `domain` for absolute URLs, superuser password through `LoadCredential`, Tika + Gotenberg for office/e-mail imports. | 28981 | `paperless-admin-password` | `paperless` |
| `pocket-id.nix` | Passkey OIDC provider. SQLite in `/var/lib/pocket-id`, `HOST`/`ACTORS_HOST` pinned to loopback, `TRUST_PROXY` for Serve, encryption key as a systemd credential. | 1411 | `pocket-id-encryption-key` | `pocket-id` |
| `glance.nix` | Feed dashboard. sops-held cookie signing key and admin password rendered into `/run/glance/glance.yaml`; server stats, service shortcuts and GitHub releases. | 8090 | `glance-auth-secret`, `glance-admin-password` | `glance` |
| `karakeep.nix` | Bookmark manager. SQLite in `/var/lib/karakeep`, Next.js `HOSTNAME` pinned to loopback, Meilisearch + headless Chromium, OpenRouter tagging and OpenCode Go/Qwen embeddings through a sops env template. | 3020, 7700, 9222 | `karakeep-openrouter-api-key`, `karakeep-opencode-api-key` | `karakeep` |
| `observability/default.nix` | Prometheus + node_exporter + smartctl exporter + Alertmanager, Grafana with provisioned datasources/dashboards, Loki + Alloy for logs, the Loki ruler's log-based alerts delivered through Alertmanager, and the always-firing Watchdog heartbeat routed to an external deadman service. | see table below | `grafana-secret-key`, `grafana-admin-password`, `discord-webhook-url`, `healthchecks-ping-url` | `grafana` |
| `observability/alerts.yml` | Prometheus alert rules. | — | — | — |
| `observability/dashboards/liberty-prime.json` | Provisioned dashboard, mounted read-only by Grafana. | — | — | — |

## Live listener map

Everything below is `127.0.0.1` (or `[::ffff:127.0.0.1]` for Tika) on purpose.

| Port | Process | Module |
|---|---|---|
| 1411 | pocket-id | `pocket-id.nix` |
| 3000 | grafana | `observability` |
| 3001 | gotenberg | `observability` via `paperless.nix` |
| 3020 | karakeep-web | `karakeep.nix` |
| 3100 / 9095 | loki (http / grpc) | `observability` |
| 5432 | postgres | `postgres.nix` |
| 7700 | meilisearch | `karakeep.nix` |
| 8080 | miniflux | `miniflux.nix` |
| 8090 | glance | `glance.nix` |
| 9090 | prometheus | `observability` |
| 9093 | alertmanager (web) | `observability` |
| 9100 | node_exporter | `observability` |
| 9222 | karakeep-browser | `karakeep.nix` |
| 9633 | smartctl exporter | `observability` |
| 9998 | tika | `observability` via `paperless.nix` |
| 12345 | alloy (own UI) | `observability` |
| 28981 | paperless (granian) | `paperless.nix` |

## Conventions

- **Options, not ad-hoc config.** Each app exposes `homelab.<app>.enable` and
  only touches the host's `configuration.nix` through that option.
- **The port is a `let` binding**, used both for the service and for
  `homelab.tailscaleServices.<app>.port` — never written twice.
- **Bind loopback explicitly.** NixOS modules often default to `0.0.0.0`
  (Pocket ID's `HOST`, Alertmanager's cluster port, Karakeep's Next.js
  `HOSTNAME`); with `tailscale0` trusted that means plain-HTTP exposure on the
  tailnet. Alertmanager's gossip listener is disabled for exactly this reason.
- **Watch for second listeners.** Pocket ID has an actor port, Alertmanager has
  a cluster port, Tika is Java and binds dual-stack. A port sweep after adding
  an app is part of the work, not a nicety.
- **Secrets are declared in the consuming module**, targeting the user that
  needs them (`owner`) or root when systemd reads the file via
  `LoadCredential`/`EnvironmentFile`.
- **Ports are chosen to avoid collisions with the shared stack** — Gotenberg
  defaults to 3000, which Grafana already owns, so it is moved rather than
  Grafana.
