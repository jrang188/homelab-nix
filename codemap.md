# Repository Atlas: homelab-nix

## Project Responsibility

The Nix flake that defines the homelab's NixOS hosts and the apps running on
them. One live host, `liberty-prime`, running plain NixOS — no Kubernetes, no
containers, no reverse proxy. Each app is a native NixOS service bound to
`127.0.0.1` and published tailnet-only as a Tailscale Service (`svc:<name>`),
which is where TLS terminates.

Deliberately **not** owned here:

- the `svc:` objects and the tailnet ACL — control-plane state, currently
  created by hand following `docs/runbooks/tailscale-services.md`, codified but
  unapplied in `opentofu-infra/terraform/tailnet/`;
- backups and disk encryption — accepted risk, see
  [ADR 0004](docs/adr/0004-unencrypted-single-disk-accepted.md).

## System Entry Points

- `flake.nix` — inputs (`nixpkgs` unstable, `disko`, `sops-nix`), one
  `nixosConfigurations.liberty-prime`, and the `checks` output.
- `hosts/liberty-prime/configuration.nix` — the host's import list plus
  per-host settings: `homelab.tailnet.domain`, which apps are enabled, firewall,
  SSH.
- `modules/tailscale.nix` — joins the tailnet with `--hostname=liberty-prime`
  and `--advertise-tags=tag:homelab`; exposes `homelab.tailnet.domain`.
- `modules/tailscale-serve.nix` — one unit that runs
  `tailscale serve --service=svc:<name> --https=443` for every
  `homelab.tailscaleServices.<name>.port`. This is the only place an app
  becomes reachable.
- `modules/postgres.nix` — the single shared PostgreSQL for apps that need
  one (Miniflux, Paperless); apps that keep their own SQLite database under
  `/var/lib` (Pocket ID, Karakeep, Grafana) do not use it.
- `modules/observability/default.nix` — Prometheus, node_exporter, smartctl
  exporter, Alertmanager, Grafana, Loki, Alloy.
- `hosts/liberty-prime/secrets.yaml` + `.sops.yaml` — every secret, per host.
- `docs/runbooks/tailscale-services.md` — creating, tagging, approving and
  verifying a Service by hand.
- `.github/workflows/ci.yml` — runs the VM checks and builds the host system.
  Publishes successful `main` commits to `deploy-liberty-prime` and uses
  build snapshots to show a system diff for PRs, including a bot comment on
  same-repository PRs.
- `.github/renovate.json` — dependency-update policy: weekly `flake.lock`
  maintenance (manual merge) and grouped, auto-merged routine action pins.

## Directory Map

| Directory | Responsibility Summary | Detailed Map |
|---|---|---|
| `modules/` | One file per concern: apps, shared services, tailnet plumbing. Every app module declares its own port, secrets and `svc:` entry. | [View Map](modules/codemap.md) |
| `docs/` | ADRs, the Tailscale Services and Pocket ID SSO runbooks, and agent-session conventions. | [View Map](docs/codemap.md) |
| `hosts/` | One directory per host, holding its configuration, disk layout and encrypted secrets. | see below |
| `tests/` | `nixosTest` checks plus an `alloy validate` check, run by CI on Linux; a throwaway age key and dummy secrets make them self-contained. | see below |

`hosts/liberty-prime/` — `configuration.nix` (imports + host settings),
`disko.nix` (disk layout, device by-id), `hardware-configuration.nix`,
`secrets.yaml`, `README.md` (reinstall and secret-rotation procedure).

`tests/vm/` — three `nixosTest`s: `secrets-decrypt.nix` (boots
`modules/secrets.nix` with the fixture key and asserts the secret lands at
`/run/secrets` with `0400 root`), `observability.nix` (Grafana, Prometheus,
Alertmanager, Loki, Alloy and the smartctl exporter) and `pocket-id-sso.nix`
(Pocket ID plus the OIDC client reconciler). `flake.nix` also has an
`alloy-config` check that runs `alloy validate`. `fixtures/test-age-key.txt` is
committed in the clear and decrypts only `fixtures/secrets.yaml`.

## Cross-Cutting Notes

- **Loopback-only is a rule, not a preference.** The firewall trusts
  `tailscale0`, so any process on `0.0.0.0` is reachable from the tailnet in
  plain HTTP, bypassing both the Service and its ACL grant. Every app binds
  `127.0.0.1`. Audit with
  `ss -ltnH | awk '{print $4}' | grep -vE '^(127\.0\.0\.1|\[::1\])'` — the only
  acceptable non-loopback answers are `:22` and `tailscaled`'s peerapi.
- **An app is four things**: a module with `homelab.<app>.enable` (Grafana is
  imported unconditionally through `modules/observability`), a loopback port, a
  `homelab.tailscaleServices.<app>.port`, and a `svc:` object created in the
  control plane *before* the host advertises it.
- **Secrets are declared by the module that consumes them**, never in a shared
  list (`tailscale-authkey` is the one exception: declared in
  `modules/secrets.nix`, consumed by `modules/tailscale.nix`); a key missing
  from the host's sops file fails at activation, not eval.
- **No Linux builder on the dev Mac.** `nix eval` and
  `nix flake check --no-build` verify wiring; builds and VM tests happen in CI
  or on the host.
- **Deploys are pull-based.** `system.autoUpgrade` checks the CI-published
  `deploy-liberty-prime` branch every 15 minutes and builds on the host.
- **Dependency updates are Renovate PRs.** Routine GitHub Actions updates are
  CI-only and auto-merge; the weekly `flake.lock` bump is a production deploy
  and stays manual. See
  [ADR 0005](docs/adr/0005-renovate-for-dependency-updates.md).
