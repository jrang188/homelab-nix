# Domain glossary

## Host

A physical machine managed by this flake, defined by `hosts/<name>/` and a
matching `nixosConfigurations.<name>` in `flake.nix`. Currently one:
`liberty-prime`, a mini PC (2-core/4-thread i5-4570T, 16 GB RAM, 512 GB SSD)
running plain NixOS. It has no Kubernetes; apps are native NixOS services bound to
`127.0.0.1` and exposed through Tailscale.

## App

A service running directly on a host via its nixpkgs NixOS module
(`services.paperless`, `services.miniflux`, …), not a container and not a
Kubernetes workload. Each app picks a loopback port, gets a `svc:` endpoint
on the tailnet, and (by decision, not by tooling) has no backup.

## Loopback-only

The binding rule every app follows: listen on `127.0.0.1`, never `0.0.0.0`.
`tailscale0` is a trusted interface, so a process on `0.0.0.0` is reachable from
the tailnet in plain HTTP — outside both its Tailscale Service and the ACL grant
that protects it. Several NixOS modules default to `0.0.0.0` (Pocket ID's
`HOST`/`ACTORS_HOST`, Alertmanager's HA cluster port), so the bind has to be
stated, then verified with a listener sweep rather than assumed.

## Tailscale Service (`svc:`)

A tailnet-side name (`https://<name>.<tailnet>.ts.net`) that proxies to a
loopback port on a host. The Nix side is
`homelab.tailscaleServices.<name>.port` in `modules/tailscale-serve.nix`,
which runs `tailscale serve --service=svc:<name> --https=443 http://127.0.0.1:<port>`
for every entry in one unit. Not the `services.tailscale.serve` module: that
writes a serve config whose endpoints are raw TCP, so it terminates no TLS and
advertises nothing. The Service object itself and its approval live in
Tailscale's control plane, which a node can join but not create — currently done
by hand, see `docs/runbooks/tailscale-services.md`. Requires a tagged host and
Tailscale ≥ 1.86.

## Service host

A node advertising a `svc:` endpoint. Distinct from the Service object: the
node supplies the backend, the control plane owns the name, VIP and TLS cert,
and approves the pairing through `autoApprovers.services`. `tailscale status
--json`'s `Self.CapMap` shows `service-host` and `services/<name>` once the node
has been accepted.

## Single sign-on (SSO)

Logging in to an app through Pocket ID as the OIDC provider. The registry is
`homelab.oidc` (`modules/oidc.nix`): a public `issuer`
(`https://pocket-id.<tailnet>`), a loopback `internalUrl` for server-side token,
userinfo and JWKS calls, and one `clients.<id>` entry per app. Clients are
reconciled into Pocket ID's API by `pocket-id-clients.service`, and each client
secret lives in sops and is read as root at runtime. SSO is additive: local
passwords stay enabled as break-glass, and apps without OIDC support (Glance)
keep their own login. See `docs/runbooks/pocket-id-sso.md`.

## sops secret

A key in `hosts/<host>/secrets.yaml`, encrypted to that host's
SSH-host-key-derived age key plus the recovery key in `.sops.yaml`,
materialized at activation under `/run/secrets/<name>` (root-owned `0400`
unless a module overrides `owner`). Declared in the module that consumes
it, never in a shared list.

## Recovery key

The `sterling_mbp` age recipient in `.sops.yaml`, whose private key is kept
in 1Password. It exists so a dead host disk doesn't make every secret in
this repo unrecoverable — the host's own key is derived from its SSH host
key, which lives on that disk.

## Unattended upgrade

`system.autoUpgrade` in `modules/auto-upgrade.nix`: the host anonymously
fetches the CI-published `deploy-liberty-prime` branch every 15 minutes.
Automatic reboots are limited to 03:00–05:00 local time. GitHub Actions
advances the branch only after a `main` commit passes the flake checks and
system build.

## Dependency update

A Renovate PR. Routine GitHub Actions updates are CI-only and auto-merged.
The weekly `flake.lock` update advances nixpkgs and the other inputs, so
merging it deploys; it is never auto-merged. See
[ADR 0005](docs/adr/0005-renovate-for-dependency-updates.md).

## Retired: k3s agent

Until 2026-11, `liberty-prime` (then named `k3s-agent-hml`) joined a
3-control-plane k3s cluster on Hetzner as an agent node over Tailscale. The
role was removed when the apps it hosted either moved to a VPS or were
deleted — see [ADR 0003](docs/adr/0003-pure-nixos-over-k3s-on-the-home-host.md).
Terms that belonged to it (control plane, agent node, flannel node-ip, join
token, drain hook, gVisor runtime class) are historical and live in ADR
0001/0002 and the cluster-side repo, not here.

## Related repositories

- [opentofu-infra](https://github.com/jrang188/opentofu-infra) — infrastructure
  that is not host config: a tailnet-only Hetzner VM for the `hermes` agent, and
  `terraform/tailnet/`, the codified form of the Tailscale Services this host
  advertises. Not a flake dependency; the two repos share conventions (tag-based
  ACL, 1Password-sourced secrets) and are applied independently.
