# 6. Pocket ID SSO for native-OIDC apps, local auth retained

## Status

Accepted (2026-12-05).

## Context

Pocket ID is already the passkey OIDC provider on `liberty-prime`, but the
apps still use their own passwords. Four of the five apps support OIDC
natively: Grafana (`auth.generic_oauth`), Miniflux (`OAUTH2_*`),
Paperless-ngx (django-allauth `openid_connect`), and Karakeep (Better Auth
generic OAuth). Glance only supports username/password (upstream issue #905).

Registering an OIDC client is runtime state in Pocket ID's database, not a
NixOS option. Pocket ID 2.19.3 exposes a `STATIC_API_KEY` for declarative
setups and its admin API accepts fixed client IDs, a full `PUT` update, and
caller-supplied client secrets, so the clients can be reconciled from the host
without a manual UI step.

## Decision

- **Enable native OIDC for the four capable apps** when
  `homelab.oidc.enable` is true. The option module
  (`modules/oidc.nix`) carries the public issuer, a loopback internal URL, and
  a registry of client definitions; each app module contributes its own entry.
- **Register clients declaratively.** `modules/pocket-id.nix` sets
  `STATIC_API_KEY` from sops and runs `pocket-id-clients.service`, a oneshot
  that creates or updates the declared clients through the admin API.
  Client secrets live in sops and are read at runtime; they never enter the
  Nix store. The unit keeps a SHA-256 state per client so a changed sops value
  rotates the Pocket ID secret.
- **Keep local credentials as break-glass.** OIDC is added alongside the
  existing admin passwords; no app has local login disabled.
- **Grafana's OIDC user is a separate org Admin.** The local `admin` account
  remains for server administration and recovery. `role_attribute_path` is a
  constant, so every Pocket ID user becomes Grafana org Admin; that is accepted
  only for the current single-user instance. Adding another Pocket ID user
  requires restricting the client with allowed user groups or mapping the role
  from a claim.
- **Glance stays on its built-in auth.** No forward-auth proxy is added.
  A future Glance fork with OIDC can plug into the same client registry.

## Consequences

- Five new sops keys: the Pocket ID static API key plus one client secret per
  app. The static key is an admin-level credential and is only exposed to
  `pocket-id.service` and `pocket-id-clients.service`.
- Account linking is a one-time manual step for Miniflux (Settings →
  Authentication), Paperless (My Profile → connect), Karakeep (automatic by
  matching email), and Grafana (new user on first OIDC login). The runbook
  covers the order and the recovery path.
- Pocket ID data loss breaks every app link because links are tied to the
  user `sub`; the clients are recreated automatically, but the links are not.
  This is the same no-backup risk recorded in ADR-0004.
- There is no new proxy or forward-auth component, and no new listener.
- Adding a future OIDC-capable app means adding a client entry and its
  provider-specific environment or settings; the provisioning unit needs no
  change.
