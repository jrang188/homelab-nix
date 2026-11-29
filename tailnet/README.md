# tailnet

Tailscale Services for `liberty-prime`, managed as code so a new app doesn't
mean clicking through the admin console.

## What lives here

- `providers.tf` — the `tailscale/tailscale` provider. Credentials come from
  the environment (`TAILSCALE_API_KEY`, or an OAuth client), never the repo.
- `services.tf` — `local.services` is the list of `svc:<name>` objects, all
  tagged `tag:homelab-svc`. One `for_each` resource, so adding an app is one
  line.

State is local (`terraform.tfstate`, gitignored). It holds service names and
VIPs — no secrets — but losing it means `tofu import` for each service.

## Adding an app

1. Add the name to `local.services` in `services.tf`.
2. `tofu apply`
3. In `homelab-nix`: `homelab.tailscaleServices.<name>.port = <port>;`

The ACL is *not* managed here and doesn't need to change: `tag:homelab-svc`
is already covered by the tag-based grant and auto-approver.

## First run

```
cd tailnet
export TAILSCALE_API_KEY=...   # settings → keys → API access token
tofu init
tofu import 'tailscale_service.this["miniflux"]' svc:miniflux   # already exists
tofu plan
tofu apply
```

`tofu plan` after the import should show only the tag being added to
`miniflux` and `grafana` being created.

## What this does not do

The host side stays in Nix: `modules/tailscale-serve.nix` generates a
`tailscale-serve-<name>` unit that runs `tailscale serve --service=... --https=443`,
which terminates TLS, fetches the certificate and advertises the endpoint.
Tailscale Services are control-plane objects, so a node can advertise one but
cannot create it — that's the gap this directory fills.
