# Runbook: Pocket ID SSO

Pocket ID is the tailnet's OIDC provider. Apps with native OIDC support can use
it for SSO while their local passwords remain as break-glass. Pocket ID has no
SSO of its own: it authenticates people with passkeys. This page covers how the
clients are registered, the one-time account links, secret rotation, and what
breaks when Pocket ID's database is lost.

It assumes the `svc:` objects exist already — every callback URL below is a
public `https://<app>.<tailnet>.ts.net` URL, so
[the Tailscale Services runbook](tailscale-services.md) comes first.

## Purpose

- One login page (`https://pocket-id.<tailnet>.ts.net`) for Grafana,
  Miniflux, Paperless-ngx and Karakeep.
- Client registration is reconciled from Nix, not clicked together in a UI.
- App passwords and Grafana's local `admin` stay valid as break-glass. SSO is
  additive, never a replacement.

## Architecture

Pocket ID listens on `127.0.0.1:1411` and is published as `svc:pocket-id`.
Two URLs appear throughout the config and they are not interchangeable:

| Option | Value | Used for |
|---|---|---|
| `homelab.oidc.issuer` | `https://pocket-id.<tailnet>.ts.net` | What browsers reach, what apps fetch discovery from, and the `iss` claim. Must match Pocket ID's `APP_URL`. |
| `homelab.oidc.internalUrl` | `http://127.0.0.1:1411` | Server-side token, userinfo and JWKS traffic. Pocket ID's `INTERNAL_APP_URL` points here, so discovery stays public but the back channel never hairpins through Tailscale Serve. |

The apps fetch the discovery document from the public issuer themselves, so
SSO still depends on the host reaching its own `tailscale serve` endpoint
(tailscaled, MagicDNS and a valid certificate). The loopback `internalUrl`
only removes the hairpin for token, userinfo and JWKS traffic.

Each app declares its client in `homelab.oidc.clients.<id>` (name, callback
URLs, launch URL, secret file, public/PKCE/consent flags). `pocket-id.nix`
serializes that registry and runs `pocket-id-clients.service`, a oneshot that
reconciles it through the admin API:

- `PUT /api/oidc/clients/<id>` updates an existing client (callback URLs
  included). Pocket ID 2.19.3 has no `PATCH` route for this; the script sends
  the complete managed state, and the omitted metadata fields reset to their
  defaults.
- `404` on the lookup creates the client instead.
- For confidential clients, a SHA-256 of the sops secret is kept under
  `/var/lib/pocket-id-clients/<id>.sha256`. When the sops value changes the
  unit registers a new Pocket ID secret and deletes the old ones.

The script is `modules/pocket-id-clients.sh`, wrapped with
`pkgs.writeShellApplication`, so shellcheck runs at build. It reads the secret
files as root; no client secret or API key enters the Nix store. The static
API key is an admin credential, exposed only to `pocket-id.service` (as
`STATIC_API_KEY`) and `pocket-id-clients.service`.

The unit runs as root with an empty capability bounding set, so it cannot read
a file owned by another user. A confidential client's secret must therefore be
root-owned. When the app also reads the file directly (Grafana does), use
`owner = "root"`, `group = "<app>"`, `mode = "0440"` so both can read it. The
module asserts this at evaluation, and the script names an unreadable file
instead of failing with a bare `Permission denied`.

The reconciler only manages the IDs that are present in the registry. Removing
an app from `homelab.oidc.clients` stops managing its client but does not
delete it from Pocket ID or remove `/var/lib/pocket-id-clients/<id>.sha256`;
delete both by hand if you want it gone.

| App | Redirect URL | Login |
|---|---|---|
| Grafana | `https://grafana.<tailnet>.ts.net/login/generic_oauth` | generic OAuth |
| Miniflux | `https://miniflux.<tailnet>.ts.net/oauth2/oidc/callback` | OIDC |
| Paperless-ngx | `https://paperless.<tailnet>.ts.net/accounts/oidc/pocketid/login/callback/` | OIDC |
| Karakeep | `https://karakeep.<tailnet>.ts.net/api/auth/callback/custom` | custom OIDC |

Glance is deliberately absent; see [the Glance caveat](#the-glance-caveat).

## Bootstrap

Secrets come first. A module that declares a sops secret fails activation if
the key is not in the host's sops file, and `nix flake check` does not catch
it.

### 1. Add the secrets

```bash
sops hosts/liberty-prime/secrets.yaml
```

Add five keys:

| Key | Used by |
|---|---|
| `pocket-id-static-api-key` | admin API credential for the provisioning unit |
| `miniflux-oidc-client-secret` | Miniflux |
| `paperless-oidc-client-secret` | Paperless-ngx |
| `grafana-oidc-client-secret` | Grafana |
| `karakeep-oidc-client-secret` | Karakeep |

All five values are generated once; none is shown in a UI. Use 32-byte hex for
every one:

```bash
for name in \
  pocket-id-static-api-key \
  miniflux-oidc-client-secret \
  paperless-oidc-client-secret \
  grafana-oidc-client-secret \
  karakeep-oidc-client-secret; do
  printf '%s %s\n' "$name" "$(openssl rand -hex 32)"
done
```

Hex matters: the static key must be at least 16 characters (Pocket ID refuses
to start below that) and each client secret must be at least 16 printable
ASCII characters. Hex also avoids quoting problems where the placeholder is
substituted into the Paperless JSON or an env file.

`pocket-id-encryption-key` is older than this feature and should already be
present.

### 2. Deploy

Deploy the config that declares the secrets (normal CI flow, or
`nixos-rebuild switch` on the host). sops-nix materializes the files under
`/run/secrets/` and starts/restarts `pocket-id.service` and
`pocket-id-clients.service`.

If this is a fresh Pocket ID, claim it at
`https://pocket-id.<tailnet>.ts.net/setup` and register the first passkey
before relying on any SSO login. The setup page is open until the first admin
exists.

### 3. Verify

On the host, as root:

```bash
systemctl status pocket-id-clients
journalctl -u pocket-id-clients -n 50 --no-pager

curl -sS -H "X-API-KEY: $(cat /run/secrets/pocket-id-static-api-key)" \
  http://127.0.0.1:1411/api/oidc/clients \
  | jq '.data[] | {id, name, callbackURLs}'
```

A clean run exits `0` and the API lists four clients: `grafana`, `karakeep`,
`miniflux`, `paperless`. The unit is a oneshot with `RemainAfterExit`, so it
stays active after a successful run; `systemctl show -p Result pocket-id-clients`
should say `Result=success`. Re-running the unit is safe and converges:

```bash
systemctl restart pocket-id-clients
```

## Linking accounts (one time per app)

The client registration is automatic; the *user* link is not. Do these once
after the first deploy, in any order.

### Miniflux

1. Log in at `https://miniflux.<tailnet>.ts.net` with
   `miniflux-admin-user` / `miniflux-admin-password` from sops.
2. **Settings → Authentication** → connect/link the Pocket ID account.

Miniflux keys the link by the OIDC subject (`sub`), not the username, and
`OAUTH2_USER_CREATION=0` refuses to create users, so the local account must be
linked before SSO can be used.

### Paperless-ngx

1. Log in locally with the `paperless-admin-password` account.
2. **My Profile → connect Pocket ID**.

Social auto-signup and social signups are disabled, so an unlinked login has
no account to land in.

### Karakeep

Sign in with Pocket ID directly. The existing account is linked by matching
email: `OAUTH_ALLOW_DANGEROUS_EMAIL_ACCOUNT_LINKING=true` and
`DISABLE_SIGNUPS=true`. The email on the Pocket ID user must match the
Karakeep account's email, or the login will not find it.

### Grafana

The first OIDC login creates a **new** Grafana user, separate from the local
`admin`; `role_attribute_path` maps it to Grafana's Admin org role. Log in
once, then keep `admin` untouched as break-glass.

`role_attribute_path` is a constant, so **every** Pocket ID user who logs in
becomes a Grafana org Admin. That is acceptable while this is a one-user
instance; before adding another Pocket ID user, restrict the Grafana client
with allowed user groups or map the role from a claim.

## Rotating a client secret

Only the sops value has to change:

```bash
sops hosts/liberty-prime/secrets.yaml   # edit e.g. grafana-oidc-client-secret
```

Deploy. sops-nix restarts both the app and `pocket-id-clients`; the unit
notices the new hash, creates the new Pocket ID secret, and deletes every
other secret on that client. The app and Pocket ID end up on the same value
with no UI step. Verify with `journalctl -u pocket-id-clients` and a login.

The two restarts run in parallel, so SSO logins can fail for a few seconds
between the app reading the new value and the reconciler registering it. The
old Pocket ID secret stays valid until the reconciler deletes it, so the
window is short and self-healing; it is not a failed rotation.

Editing `hosts/<host>/secrets.yaml` alone does not re-render `/run`; deploy (or
run the NixOS activation) to apply the change. The secret's `restartUnits` then
restarts the app and the reconciler.

## Recovering from a Pocket ID data reset

Losing `/var/lib/pocket-id` wipes the clients and users. Changing or losing
the `pocket-id-encryption-key` leaves the rows in place but makes the stored
signing material undecryptable, so Pocket ID has to be reset or re-encrypted.
Either way, app-side links store the Pocket ID `sub`, so every link is stale,
even if the app still has the old client secret.

The clients themselves are not hand-rebuilt: the provisioning unit creates
missing clients on its next run and re-registers the same sops secret value,
so app configuration does not change. Force it if needed:

```bash
systemctl restart pocket-id-clients
```

Then:

1. Claim the new Pocket ID at `/setup` and register a passkey.
2. Redo the per-app links above (Miniflux, Paperless, Karakeep).
3. Check Grafana for a duplicate SSO user, since the old `sub` maps to
   nothing; a fresh login creates one and the old entry can be deleted.

## The Glance caveat

Glance has no OIDC support upstream (issue #905) and is not part of this
feature. It stays on its built-in username/password login and does not appear
on Pocket ID's My Apps page. A dynacat fork with SSO exists, but switching to
it is out of scope here.

## Troubleshooting

| Symptom | Cause |
|---|---|
| Activation fails with `/run/secrets/...` missing | A declared secret is not in `hosts/liberty-prime/secrets.yaml`. Add the key, then deploy; eval checks do not catch this. |
| `pocket-id-clients` exits with `Permission denied` on a secret | The secret is owned by the app user, and the unit has no `CAP_DAC_OVERRIDE`. Make it root-owned (`group = "<app>"`, `mode = "0440"` if the app reads it directly), then redeploy. |
| `pocket-id-clients` exits "API did not become ready" | `pocket-id.service` is not up. Check `journalctl -u pocket-id` first; the unit retries readiness for 30 s. |
| Provisioning calls return 401/403 | The static API key is empty or stale. Check `/run/secrets/pocket-id-static-api-key`, then restart `pocket-id` and `pocket-id-clients`. |
| Pocket ID rejects login with `invalid redirect_uri` | Callback URL drift between the app and the client registry. Check it with the API command above, fix `homelab.oidc.clients`, redeploy (the client file change restarts the unit). |
| Login succeeds but the app says no account / signup disabled | Expected with creation and signups off. Link the local account first (Miniflux, Paperless). |
| Karakeep logs in to an empty account | Email mismatch, so email-based linking did not match. Align the addresses or link manually. |
| Grafana SSO user has no access | `role_attribute_path`/claims or org mapping; confirm the SSO user is distinct from local `admin`. |
| Every app fails after a Pocket ID reset | Clients exist but the `sub` links are gone; redo the per-app linking steps. |
| All four SSO logins fail at once | The host can't fetch its own public discovery URL, or tailscaled / `tailscale serve` / MagicDNS / the certificate is down. Local logins still work; check `tailscale status` and the serve config first. |
