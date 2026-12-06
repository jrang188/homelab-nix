# homelab-nix

NixOS host configurations for the homelab, as a Nix flake. Structured
multi-host-ready (`hosts/<name>/` per machine, shared `modules/`) even
though there's currently one host:

- **`liberty-prime`** — a physical mini PC (2-core/4-thread i5-4570T, 16 GB,
  512 GB SSD) running plain NixOS. No Kubernetes: it hosts apps as native
  NixOS services, exposed to the tailnet only. See [`docs/adr/`](docs/adr/)
  for why, and [`CONTEXT.md`](CONTEXT.md) for the vocabulary used
  throughout.

The Hetzner k3s cluster and the sibling `homelab-k8s` repo this host used
to join are retired from this host's point of view — see
[ADR 0003](docs/adr/0003-pure-nixos-over-k3s-on-the-home-host.md).

## What runs here

Each app is a native NixOS service on loopback, published as a Tailscale
Service; TLS terminates in Tailscale, so nothing needs a reverse proxy or a
public port.

| Service | URL (tailnet only) | Loopback port |
|---|---|---|
| Miniflux (RSS) | `https://miniflux.tail8255cc.ts.net` | 8080 |
| Grafana | `https://grafana.tail8255cc.ts.net` | 3000 |
| Paperless-ngx (documents) | `https://paperless.tail8255cc.ts.net` | 28981 |
| Pocket ID (passkey SSO) | `https://pocket-id.tail8255cc.ts.net` | 1411 |
| Glance (dashboard) | `https://glance.tail8255cc.ts.net` | 8090 |
| Karakeep (bookmarks) | `https://karakeep.tail8255cc.ts.net` | 3020 |

Supporting services stay loopback-only: Prometheus (9090), Alertmanager (9093),
node_exporter (9100, scraped by Prometheus), the smartctl exporter (9633),
Alloy's own UI (12345), PostgreSQL (5432), Paperless's Tika (9998) and
Gotenberg (3001), and Karakeep's Meilisearch (7700) and headless Chromium
(9222). Loki (3100) and the Alloy OTLP receiver (4318) also listen on
loopback, but are published as `svc:loki` / `svc:alloy` so the hermes VM can
push its journal and gateway metrics; neither ingress has authentication.
Grafana is the only monitoring-stack service published for humans.

Verify the app layer from any tailnet machine — use GET, not `curl -I`, since
Granian and Pocket ID do not answer HEAD promptly:

```
for u in glance miniflux karakeep grafana paperless pocket-id; do
  printf '%-10s ' "$u"
  curl -sS -m 20 -o /dev/null -w '%{http_code}\n' "https://$u.tail8255cc.ts.net/"
done
```

See [`codemap.md`](codemap.md) for a directory-level map of the repo.

## Using this flake

```
nix flake check --all-systems        # evaluate everything; builds+runs the
                                      # VM tests if a Linux builder exists
nix flake check --no-build --all-systems   # eval only, no builds - works
                                            # without a Linux builder
```

This repo's own dev machine has no Linux builder configured, so the VM
tests (`tests/vm/`) only actually run in CI
([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) — check results
with `gh run list` / `gh run view` after pushing. `nix eval` still verifies
config wiring locally without building, e.g.:

```
nix eval .#nixosConfigurations.liberty-prime.config.networking.hostName
nix eval .#checks.x86_64-linux.secrets-decrypt.drvPath
```

**Deploy a change** by merging it into `main`. CI tests the flake and builds
the `liberty-prime` system before publishing the commit. The host then pulls
it on its next 15-minute check. See [host upgrades](hosts/liberty-prime/README.md#upgrades)
for the one-time rollout and how to check the deployment.

For reviews, the PR's **System diff** in the GitHub Actions run summary shows
package changes and the system size delta against the PR's exact base commit.
It reuses a snapshot from `main` when available and rebuilds the base on a
cache miss. On same-repository PRs, the workflow also posts or updates a single
bot comment with the diff. Fork PRs can read the Actions summary.

**Edit a host's secrets** (sops-nix, age key derived from that host's own
SSH host key):

```
sops hosts/<host>/secrets.yaml
```

**Install a host** (partitions via disko, installs from this flake in one
shot):

```
nix run github:nix-community/nixos-anywhere -- \
  --flake .#<hostname> root@<installer-ip>
```

**Add another host**: create `hosts/<name>/`, add a matching
`nixosConfigurations.<name>` in `flake.nix`. Note `flake.nix` currently
hardcodes `system = "x86_64-linux"` once, shared across
`nixosConfigurations` and `checks` — a host on a different architecture
needs that generalized first.

See [`CLAUDE.md`](CLAUDE.md) / [`AGENTS.md`](AGENTS.md) for the fuller
architecture notes (secrets flow, unattended upgrades, the accepted
unencrypted-disk risk) aimed at coding agents working in this repo.

## Dependency updates

Renovate (the hosted Mend app) maintains `flake.lock` and the GitHub Actions
pins — policy in [`.github/renovate.json`](.github/renovate.json), rationale in
[ADR 0005](docs/adr/0005-renovate-for-dependency-updates.md). A weekly Monday
PR runs `nix flake update`; it is **never auto-merged**, because merging
deploys and CI only boots the secrets, observability and Pocket ID SSO stacks.
Routine action updates are grouped and auto-merged; major action bumps stay
manual. The Dependency Dashboard issue lists pending work. If Renovate is
unavailable, `nix flake update` plus a normal PR is the fallback.

## Tailnet services as code

Tailscale Services (`svc:` names like `miniflux.tail8255cc.ts.net`) are
control-plane objects, so they live in the sibling
[opentofu-infra](https://github.com/jrang188/opentofu-infra) repo, under
`terraform/tailnet/`, as one `for_each` map — adding an app is one line there
plus one line of Nix. The ACL is written once: every service carries
`tag:homelab-svc`, covered by a tag-based grant and auto-approver.

That root is managed from its local state (see its README before planning).
The host can only advertise a Service that already exists, so apply
`terraform/tailnet` before deploying a new `homelab.tailscaleServices` entry;
the manual runbook below is the fallback if the root is unavailable.

The host side is `modules/tailscale-serve.nix`, which generates
`homelab.tailscaleServices.<name>.port` units. A node advertises a Service but
cannot create it, which is why the objects live in the other repo.

The manual equivalent — console or API, no OpenTofu — is
[`docs/runbooks/tailscale-services.md`](docs/runbooks/tailscale-services.md):
create the object and tag it **before** rebuilding, or the advertisement is
dropped and needs a clear-and-re-advertise afterwards.

## Renaming a host

The host name appears in these places and they must move together:

1. `hosts/<name>/` (the directory, including `secrets.yaml`),
2. `networking.hostName` in that host's `configuration.nix`,
3. the `nixosConfigurations.<name>` attribute in `flake.nix`,
4. the `path_regex` in `.sops.yaml`,
5. `--hostname=<name>` in `modules/tailscale.nix` (the tailnet device name
   is otherwise sticky — `extraSetFlags` apply it via `tailscale set`),
6. the system build and `deploy-<name>` branch in `.github/workflows/ci.yml`.

The age key is derived from the SSH host key, which a rename doesn't
touch, so no re-encryption is needed. Leave a
`nixosConfigurations.<old-name> = self.nixosConfigurations.<new-name>;`
alias in `flake.nix` for one release, because the host's own
`nixos-upgrade.timer` still asks for the old attribute on `deploy-<old-name>`
until it has switched. Publish the transition commit to both deployment
branches so the running timer can pick it up.
