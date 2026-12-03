# 5. CI asks the host to upgrade instead of polling faster

## Status

Accepted (2026-12-02).

## Context

A `main` push reaches `liberty-prime` in two hops: CI builds and publishes the
commit to `deploy-liberty-prime` (about 10 minutes, dominated by the host
system build), then `system.autoUpgrade` picks it up on the next 15-minute
tick. The second hop is the easily removable one, but the obvious fix — polling
every minute — leaves a permanent timer whose only job is to narrow a window,
and reruns `nixos-rebuild boot` on each tick whenever an update is staged and
waiting for the reboot window.

Two push mechanisms were considered:

- **Long-lived SSH key in a repository secret.** Simple to write, but it is a
  credential that grants root-equivalent access to the host and sits in GitHub
  indefinitely.
- **A tailnet identity per workflow run.** The runner joins as an ephemeral,
  tagged node and uses Tailscale SSH; authorisation is the policy file, and the
  node disappears when the job ends.

## Decision

Let CI trigger the host over Tailscale SSH, and keep the timer.

- `trigger-liberty-prime` runs only after `publish-liberty-prime` succeeds on
  `main`, joins as `tag:ci-deploy` via the Tailscale GitHub Action, and runs
  `systemctl start --no-block nixos-upgrade.service` as the `ci-deploy`
  account.
- `ci-deploy` exists for that one argv. Its sudo rule is an exact match with no
  wildcards, and NixOS gives it no key-based SSH access; Tailscale SSH is the
  only way in.
- The job passes no branch or revision. `nixos-upgrade.service` resolves
  `deploy-liberty-prime` itself, so the trigger cannot point the host at
  anything CI has not published.
- The 15-minute timer stays as the fallback: the host is behind NAT and
  occasionally offline, and the trigger has no retry.

## Consequences

- The gap between a green `main` run and the host applying it drops from up to
  15 minutes to a few seconds, without touching the reboot window or the CI
  gate.
- The tailnet gains a `tag:ci-deploy` identity that can log in to `tag:homelab`
  as `ci-deploy`. That is a real, if narrow, grant: it lives in the tailnet
  repo (the policy rule and `tailscale_federated_identity`), so revoking it is
  a `tofu apply` there, not a change to this repo.
- Two values (`TS_OAUTH_CLIENT_ID`, `TS_AUDIENCE`) are repository secrets,
  produced by `tailscale_federated_identity` in the tailnet repo rather than
  by hand. The job skips with a warning while they are absent, so a
  half-configured repo degrades to the old behaviour instead of failing.
- The trigger is a start, not a queue. If an upgrade is already running it does
  nothing; the next tick applies the newer commit.
