# 3. Pure NixOS on the home host, not k3s-on-NixOS

## Status

Accepted (2026-11-28). Supersedes
[ADR 0001](0001-tailscale-subnet-routes-for-home-agent-pod-network.md) and
[ADR 0002](0002-autoupgrade-plus-drain-hook-replaces-kured.md).

## Context

`liberty-prime` (then `k3s-agent-hml`) joined a 3-control-plane k3s cluster
on Hetzner as an agent node, over Tailscale. It was the only node with real
disk, so every stateful workload landed there via `local-path`.

By late 2026 that arrangement had stopped paying for itself:

- The Hetzner control planes sat at 94–96% memory with no workloads on
  them; the cluster was platform-only.
- The apps on the home node were Hermes Agent (moved to a VPS), Authentik
  (no OIDC clients anywhere; server OOMKill-looping), and SearXNG (a single
  stateless container).
- Every stateful workload depended on `local-path` PVCs on a single SSD
  with `reclaimPolicy: Delete`.
- Running k3s on NixOS means maintaining the k3s module, a drain/uncordon
  hook and a drain-scoped ServiceAccount, a gVisor runtime class on both
  sides, and the Tailscale/flannel routing workarounds from ADR 0001 — all
  to schedule three containers.
- A single-node k3s has no HA story anyway; the HA lived on the control
  planes, which hosted nothing.

Meanwhile every app worth running has a first-class NixOS module
(`services.paperless`, `services.miniflux`, `services.actual`, …), and the
host has a LAN IP and its own disk, so the things Kubernetes was
compensating for (scheduling, storage, service discovery) are either
unnecessary or native.

## Decision

Run plain NixOS on the home host. Apps are native services bound to
`127.0.0.1`, exposed per-app through Tailscale Services (`svc:` names),
with sops-nix for secrets and `system.autoUpgrade` for the lifecycle.

Remove from this repo: `modules/k3s-agent.nix`, `modules/gvisor.nix`,
`modules/drain-hook.nix`, the `k3s-token`/`k3s-drain-token` secrets, and
`--accept-routes` (which only existed for the cluster's flannel routes).
Host renamed `k3s-agent-hml` → `liberty-prime`.

## Consequences

- `system.autoUpgrade` remains responsible for applying and rebooting the host
  (`nixos-upgrade.timer`). It follows the branch published by CI; see the
  [host upgrade procedure](../../hosts/liberty-prime/README.md#upgrades).
  The drain/uncordon hook from ADR 0002 is gone because there is nothing to drain.
- No orchestrator means no self-healing, no rolling deploys, no resource
  scheduling. Accepted: one host, one user, apps that either work or are
  visible as failed systemd units.
- Tailscale Services replace Ingress/Traefik/cert-manager. Each app needs
  its `svc:` definition approved in the Tailscale console once.
- The Hetzner cluster is now unrelated to this repo. Keeping k8s as a
  learning lab is a separate decision and would need its own host; the
  home node is not it.
- A future return to containers should start from a deliberate choice
  (e.g. a second host running k3s for a lab) rather than by re-adding an
  agent role here.
