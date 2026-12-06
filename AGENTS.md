# Agent skills

This file provides guidance to any coding agent when working with code in this repository.

## What this repo is

A Nix flake defining NixOS host configurations for the user's homelab.
Currently one host, `liberty-prime`: a physical mini PC running plain
NixOS. It has no Kubernetes — apps run as native NixOS services and are
reachable only over the tailnet. It previously joined a 3-control-plane
k3s cluster on Hetzner as an agent; that role was removed
(`docs/adr/0003-pure-nixos-over-k3s-on-the-home-host.md`), and the
cluster-side repo (`homelab-k8s`) is out of scope. The repo is structured
multi-host-ready (`hosts/<name>/`, shared `modules/`) since more hosts are
expected.

`tailnet/` does not live here: the Tailscale Services (`svc:` objects) that
expose apps are control-plane resources a node can advertise but not create, so
they are codified in `../opentofu-infra/terraform/tailnet/` and managed from
that root's local state. The ACL there is tag-based (`tag:homelab-svc`) and
should not need per-service edits. Adding an app is one line there plus one
`homelab.tailscaleServices.<name>.port` here; apply the tailnet root first,
because a missing Service fails silently at advertise time.

Doing it without OpenTofu (normal shape of the three steps, the ETag rule, and
the re-advertise ordering that services are easy to get wrong):
`docs/runbooks/tailscale-services.md`.

## Commands

- `nix flake check --all-systems` — evaluates everything and, if a Linux
  builder is available, builds+runs the VM tests.
- **No Linux builder exists on the primary dev machine** (Apple Silicon Mac,
  no `nix.linux-builder`/remote builder configured) — `nix eval` verifies
  wiring/option values without building, but the VM tests only actually
  execute in CI.
  - Eval a config value without building:
    `nix eval .#nixosConfigurations.liberty-prime.config.<path>`
    (e.g. `.config.system.autoUpgrade.dates`).
  - Eval-check a VM test derivation without running it:
    `nix eval .#checks.x86_64-linux.secrets-decrypt.drvPath`.
  - `nix flake check --no-build --all-systems` — full eval pass, no builds;
    catches wiring/type errors even without a builder.
- CI (`.github/workflows/ci.yml`) runs `nix flake check --all-systems` and
  builds the host system. Passing `main` runs publish to `deploy-liberty-prime`.
  Check with `gh run list` / `gh run view` after pushing.
- Dependency updates: Renovate opens PRs from `.github/renovate.json`; see
  the Dependency Dashboard issue or `gh pr list --author renovate[bot]`.
  Weekly flake PRs merge by hand; routine action PRs auto-merge.
- Edit a host's secrets: `sops hosts/<host>/secrets.yaml`. The host's age
  key is derived from its own SSH host key, so editing works from any
  machine holding the `sterling_mbp` recovery key (registered in
  `.sops.yaml`).
- Trigger an immediate deploy of the published commit from the host with
  `systemctl start --no-block nixos-upgrade.service`. See
  `hosts/liberty-prime/README.md#upgrades` for bootstrap and rollback.
- Install a host: `nix run github:nix-community/nixos-anywhere -- --flake
  .#<hostname> root@<installer-ip>`.

## Architecture

### Apps and exposure

Apps are native NixOS services, not containers, enabled through
`homelab.<app>.enable` (Grafana is the exception: importing
`modules/observability` enables it). Each one does three things:

- **Binds `127.0.0.1`.** The firewall trusts `tailscale0`, so any process on
  `0.0.0.0` is reachable from the tailnet in plain HTTP, outside both the
  Service and its ACL grant. Several modules default to `0.0.0.0` — Pocket ID's
  `HOST`/`ACTORS_HOST`, Alertmanager's cluster port — so pin them explicitly.
- **Exposes `homelab.tailscaleServices.<name>.port`**, which
  `modules/tailscale-serve.nix` turns into
  `tailscale serve --service=svc:<name> --https=443 http://127.0.0.1:<port>`.
- **Has a `svc:` object tagged `tag:homelab-svc` created before the host
  advertises it.** Approval is evaluated at advertise time and is never
  retroactive; the runbook covers the recovery.

| Service | Port | Module |
|---|---|---|
| Miniflux | 8080 | `modules/miniflux.nix` |
| Grafana | 3000 | `modules/observability` |
| Loki (hermes ingest) | 3100 | `modules/observability` |
| Alloy OTLP receiver (hermes ingest) | 4318 | `modules/observability` |
| Paperless-ngx | 28981 | `modules/paperless.nix` |
| Pocket ID | 1411 | `modules/pocket-id.nix` |
| Glance | 8090 | `modules/glance.nix` |
| Karakeep | 3020 | `modules/karakeep.nix` |

Prometheus (9090), Alertmanager (9093), node_exporter (9100), the smartctl
exporter (9633), Alloy's own UI/metrics listener (12345) and PostgreSQL (5432)
are loopback-only. Grafana is published for humans; Loki (3100) and the Alloy
OTLP receiver (4318) are published as `svc:loki` / `svc:alloy` only so the
hermes VM can push its journal and gateway metrics, and neither ingest ingress
has authentication. Paperless pulls in Tika (9998) and Gotenberg (3001) for
office/e-mail imports, and Karakeep pulls in Meilisearch (7700) and a headless
Chromium (9222) for search and screenshots.

### Single sign-on

Pocket ID is the OIDC provider for Grafana, Miniflux, Paperless-ngx and
Karakeep. `modules/oidc.nix` is the shared contract; each app module adds its
client when `homelab.oidc.enable` is true (the default when Pocket ID is on),
and `modules/pocket-id.nix` reconciles those clients through the Pocket ID
admin API using `STATIC_API_KEY` from sops. Client secrets live in sops;
`modules/pocket-id-clients.sh` supplies them and rotates them when the sops
value changes. The reconciler runs as root with an empty capability bounding
set, so those files must be root-owned (an app that reads its own file uses
`group = "<app>"`, mode `0440`). Local passwords stay enabled as break-glass.
Glance has no OIDC support and stays on its own auth. The by-hand linking steps
are in `docs/runbooks/pocket-id-sso.md`.

When adding an app, sweep for stray listeners before calling it done:
`ss -ltnH | awk '{print $4}' | grep -vE '^(127\.0\.0\.1|\[::1\])'` — the only
acceptable answers are `:22` and tailscaled's peerapi. That sweep is how
Alertmanager's gossip port was caught.

### Secrets flow (sops-nix)

Each host's age key is derived from its own SSH host key at activation
(`sops.age.sshKeyPaths`, set in `modules/secrets.nix`) — no separately
managed age keys for real hosts. A recovery key (`sterling_mbp` in
`.sops.yaml`) is kept in 1Password so a dead disk doesn't lock the user
out of everything. VM tests can't use a real host key (it doesn't exist at
eval time), so they override `sops.age.keyFile` / `sops.defaultSopsFile` to
a throwaway, committed-in-the-clear test key
(`tests/vm/fixtures/test-age-key.txt`) that only decrypts the dummy fixture
(`tests/vm/fixtures/secrets.yaml`).

Every module that declares `sops.secrets.<name>` must have that key present
in whatever sops file is in play for a given eval. A mismatch (secret
declared but absent from the file) fails hard at NixOS **activation**, not
at eval time — `nix eval`/`nix flake check --no-build` won't catch it, only
an actual VM boot will. Declare each secret in the module that consumes it
(`tailscale-authkey` is the exception: declared in `modules/secrets.nix` and
consumed by `modules/tailscale.nix`), rather than centralizing unrelated
secrets in `modules/secrets.nix`, or a VM test importing one module but not
another will fail this way.

`homelab-nix` is a public GitHub repo, so `system.autoUpgrade`'s unattended
`nixos-rebuild switch --flake github:...` fetches it anonymously — there is
no token in `nix.conf` and nothing to rotate. (An earlier revision carried
a `github-access-tokens` nix.conf fragment while the repo was private; it
has been removed.)

### Unattended upgrades

`system.autoUpgrade` pulls the latest CI-published commit from
`deploy-liberty-prime` every 15 minutes, with automatic reboots limited to
03:00–05:00 local time. Unit names are
`nixos-upgrade.service`/`nixos-upgrade.timer`. Only CI advances the deployment
branch; it must match `deploy-${networking.hostName}`.

### Dependency updates (Renovate)

The hosted Mend Renovate app owns `flake.lock` and the GitHub Actions pins;
policy lives in `.github/renovate.json` and the rationale in
[ADR 0005](docs/adr/0005-renovate-for-dependency-updates.md). A weekly
lock-file-maintenance PR runs `nix flake update` (Monday early,
America/Vancouver). Because merging `main` deploys and CI only boots the
secrets, observability and Pocket ID SSO stacks, that PR is **never
auto-merged** — review the system diff and the app versions it changes.
Routine action updates (digest/pin/patch/minor) are grouped and auto-merged;
major action bumps stay manual.

Renovate is the only dependency bot: Dependabot has no Nix ecosystem, and a
scheduled `update-flake-lock` workflow would create PRs with `GITHUB_TOKEN`
that do not trigger CI. Bare action SHAs without a `# vX` comment are
invisible to Renovate; `DIX`'s nixpkgs ref in `ci.yml` is intentionally
unmanaged. If Renovate stops producing the weekly PR, `nix flake update` and a
normal PR are the fallback.

### Accepted risk: no encryption, no backups

The disk is a single unencrypted ext4 SSD and there is no backup
mechanism of any kind. App data loss is total; physical access to the
machine compromises app data *and* every sops secret. This is a deliberate
decision recorded in `docs/adr/0004-unencrypted-single-disk-accepted.md`, not
an oversight — don't add a backup stack or propose LUKS as a drive-by change.

### Host naming

The host name appears in the `hosts/<name>/` directory
(including `secrets.yaml`), `networking.hostName`, the
`nixosConfigurations.<name>` attribute, `.sops.yaml`'s `path_regex`, and
`--hostname=` in `modules/tailscale.nix`, as well as the host build and
deployment branch in `.github/workflows/ci.yml`. The rename to `liberty-prime`
is complete (2026-11-28); its one-release `k3s-agent-hml` flake alias has
been dropped.

Note that `networking.hostName` only reaches the running kernel at boot —
a switch updates `/etc/static/hostname` but not the live hostname. Use
`systemctl restart systemd-hostnamed` after a rebuild, or reboot.

### Adding another host

`flake.nix` currently hardcodes `system = "x86_64-linux"` once, shared
across `nixosConfigurations` and `checks` — a second host on a different
architecture (e.g. aarch64) needs that generalized, not just a new
`hosts/<name>/` directory.

### Domain docs / ADRs / issue tracking

`CONTEXT.md` (glossary) and `docs/adr/` capture non-obvious decisions
(secrets scoping, the pure-NixOS choice, the accepted disk risk) per the
conventions in `docs/agents/domain.md` — read both before cross-cutting
changes. Issue tracking and triage conventions (GitHub Issues via `gh`) are
in `docs/agents/`.

Direction-of-travel documents: `codemap.md` (repo atlas), `modules/codemap.md`
(every module, its port and its secrets) and `docs/codemap.md` (ADRs and
runbooks). Update them in the same commit as the code they describe —
`modules/codemap.md`'s port table is the fastest way to see whether a listener
audit still matches the config.

### Issue tracker

Issues live in this repo's GitHub Issues. See `docs/agents/issue-tracker.md`.

### Triage labels

Five canonical labels with default names. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context layout: `CONTEXT.md` + `docs/adr/` at repo root. See
`docs/agents/domain.md`.
