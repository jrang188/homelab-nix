# 5. Renovate owns dependency updates

## Status

Accepted (2026-12-04).

## Context

`flake.lock` pins `nixpkgs` (`nixos-unstable`), `disko`, and `sops-nix`.
Nothing scheduled an update; the 2026-12-04 bump was manual and reactive —
Karakeep had a runtime SQLite crash that only a newer nixpkgs fixed, and the
same bump needed a regenerated Glance secret. Every merge to `main` is a
deploy: CI runs the VM checks and a full system build, then publishes to
`deploy-liberty-prime`, and the host applies it within 15 minutes.

GitHub Actions are pinned by SHA, mostly with `# vX` comments. Dependabot
cannot update `flake.lock` (it has no Nix ecosystem), only the actions. Its
PRs also run with a read-only `GITHUB_TOKEN`, which is why the system-diff
comment already skips `dependabot[bot]`. The alternative — a scheduled
`nix flake update` plus `update-flake-lock` — opens its PR with
`GITHUB_TOKEN`, and GitHub does not start workflows for those PRs, so CI
would not run without storing a PAT. The repo currently needs no tokens.

CI is not a runtime test for every app. Only the observability stack is
booted in a VM test; Glance, Karakeep, Miniflux, Paperless, and Pocket ID are
built but not started. `FailedSystemdUnit` would catch a crashed unit, but
`discord-webhook-url` is still a `REPLACE_ME` placeholder, so notification
delivery is not a safety net yet.

## Decision

Use the Mend Renovate hosted app, configured in `.github/renovate.json`:

- **Nix manager enabled.** Weekly `lockFileMaintenance` (`nix flake update`)
  on Monday before 05:00 America/Vancouver. One PR updates all inputs
  because they are branch refs, not versioned tags.
- **`flake.lock` is never auto-merged.** Merging deploys, and CI cannot boot
  every app.
- **GitHub Actions updates** are grouped (digest/pin/patch/minor) and
  auto-merged; major action bumps stay separate and manual.
- The Dependency Dashboard is enabled. No other dependency managers are
  configured.

The one bare-SHA action pin, `DeterminateSystems/nix-installer-action`, was
repinned from an untagged `main` commit to the latest release (`v23`) with a
`# v23` comment so Renovate can track it. A bare SHA without a version
comment is invisible to Renovate by design.

## Consequences

- A weekly flake PR is the normal source of deploy commits, replacing reactive
  manual `nix flake update`. Review the system diff before merging: a green
  build is not proof that every app starts.
- Routine action churn is zero-touch. A bad action bump fails its own PR, and
  if one slips through it blocks `publish` rather than deploying.
- Renovate's Nix manager is beta. If it stops producing lockfile PRs, the
  fallback is a manual `nix flake update`; do not add a `GITHUB_TOKEN`-based
  update workflow without a token that can trigger CI.
- Closing a weekly flake PR does not skip the update; the next schedule
  recreates it. To hold a bump, pin the input or disable lock-file
  maintenance.
- The `DIX` nixpkgs ref in `ci.yml` is deliberately unmanaged: it exists
  because the host's nixpkgs has dix 2.2 and snapshots need 3.0.
- If the alerting path is fixed later, auto-merging `flake.lock` becomes a
  separate decision; this ADR does not grant it.
