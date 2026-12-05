# docs/

## Responsibility

The reasoning behind the configuration, and the procedures that are not worth
automating yet. Anything here explains *why* or *how by hand*; the *what* lives
in `modules/` and `hosts/`. The glossary is `CONTEXT.md` at the repo root, not
here.

## Contents

| Path | What it holds |
|---|---|
| `adr/0003-pure-nixos-over-k3s-on-the-home-host.md` | **Current.** Why this host runs plain NixOS with native services instead of joining a k3s cluster. |
| `adr/0004-unencrypted-single-disk-accepted.md` | **Current.** The accepted risk: one unencrypted SSD, no backups, total app-data loss on failure. Do not add a backup stack or LUKS as a drive-by change. |
| `adr/0005-renovate-for-dependency-updates.md` | **Current.** Renovate owns `flake.lock` (weekly, manual merge) and the action pins (routine ones auto-merged); why not Dependabot. |
| `adr/0006-pocket-id-sso-with-local-auth-retained.md` | **Current.** Native OIDC for the four capable apps, declarative client registration through the Pocket ID admin API, local passwords kept as break-glass, and why Glance stays on its own auth. |
| `adr/0001-tailscale-subnet-routes-for-home-agent-pod-network.md` | Superseded. Tailnet subnet routes for the k3s pod network. |
| `adr/0002-autoupgrade-plus-drain-hook-replaces-kured.md` | Superseded. The k3s-era upgrade path. |
| `runbooks/tailscale-services.md` | Creating a `svc:` object, tagging it `tag:homelab-svc`, approving the host, re-advertising after a tag change, and verifying — by console or API. Also the two silent failure modes that make a correct-looking setup unreachable. |
| `runbooks/pocket-id-sso.md` | Linking the existing accounts to Pocket ID, rotating a client secret, and recovering after a Pocket ID data reset. |
| `agents/domain.md` | How agent sessions consume `CONTEXT.md` and `docs/adr/`. |
| `agents/issue-tracker.md` | Issues live in this repo's GitHub Issues. |
| `agents/triage-labels.md` | The five canonical triage labels. |

## Conventions

- **An ADR records a decision that constrains future work**, not a change log.
  ADRs 0001 and 0002 are kept rather than deleted so the sequence of reasoning
  survives; a superseded ADR gets a pointer to its successor.
- **A runbook is for something with control-plane or by-hand steps.** Anything
  fully declarative belongs in `modules/` with a comment explaining the trap, not
  in a doc that can drift.
- **Procedures mention the failure mode they prevent.** A step whose omission
  fails silently (an unadvertised Service, an ETag that is already quoted) is
  worth a line of explanation, because the symptom never points at the cause.
