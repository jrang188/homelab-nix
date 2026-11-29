# Domain glossary

## Host

A physical machine managed by this flake, defined by `hosts/<name>/` and a
matching `nixosConfigurations.<name>` in `flake.nix`. Currently one:
`liberty-prime`, a mini PC (4-core i5-4570T, 16 GB RAM, 512 GB SSD) running
plain NixOS. It has no Kubernetes; apps are native NixOS services bound to
`127.0.0.1` and exposed through Tailscale.

## App

A service running directly on a host via its nixpkgs NixOS module
(`services.paperless`, `services.miniflux`, …), not a container and not a
Kubernetes workload. Each app picks a loopback port, gets a `svc:` endpoint
on the tailnet, and (by decision, not by tooling) has no backup.

## Tailscale Service (`svc:`)

A tailnet-side name (`https://<name>.<tailnet>.ts.net`) that proxies to a
loopback port on a host, declared in Nix via
`services.tailscale.serve.services.<name>.endpoints`. The NixOS module only
writes the serve config; the service definition and approval live in
Tailscale's control plane. Requires a tagged host and Tailscale ≥ 1.86.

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

`system.autoUpgrade` in `modules/auto-upgrade.nix`: weekly, pull-based,
`allowReboot = true`, fetching this private flake with the
`github-access-tokens` nix.conf fragment. The only automated lifecycle
mechanism on the host.

## Retired: k3s agent

Until 2026-11, `liberty-prime` (then named `k3s-agent-hml`) joined a
3-control-plane k3s cluster on Hetzner as an agent node over Tailscale. The
role was removed when the apps it hosted either moved to a VPS or were
deleted — see [ADR 0003](docs/adr/0003-pure-nixos-over-k3s-on-the-home-host.md).
Terms that belonged to it (control plane, agent node, flannel node-ip, join
token, drain hook, gVisor runtime class) are historical and live in ADR
0001/0002 and the cluster-side repo, not here.

## Related repositories

- [opentofu-infra](https://github.com/jrang188/opentofu-infra) — OpenTofu/Terraform
  code provisioning the now-retired Hetzner k3s control planes using the
  `kube-hetzner` module. No longer a dependency of this flake.
