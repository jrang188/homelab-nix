# Runbook: Tailscale Services by hand

The `svc:<name>` objects that expose apps (`https://miniflux.<tailnet>.ts.net`)
are **control-plane** resources: a node can advertise one, but cannot create
it. The codified version is `../opentofu-infra/terraform/tailnet/`; this page
is the manual equivalent for when that is not applied.

Adding an app is three things, in this order (order matters — see
[Troubleshooting](#troubleshooting)):

1. the ACL rule that grants members access and auto-approves the host (once)
2. the Service object itself, tagged `tag:homelab-svc`
3. the host re-advertising the endpoint with the Nix-side port

If you have console access and no need to script this, the console covers
steps 1 and 2 with no API token and no ETag handling:

- **Access controls → Edit** → add the three blocks → **Save**
- **Services → Advertise → Define a Service** → name, endpoint `tcp:443`,
  tag `tag:homelab-svc` → **Add service**

The one thing the console does not document is *re-tagging* an existing
service. If a service already exists untagged (as `svc:miniflux` did), look for
an edit affordance on it; otherwise delete and re-Define it, or use the single
`PUT` in step 2. Either way, step 3 is unchanged and still required.

## Prerequisites

| Thing | Where | Notes |
|---|---|---|
| API token | Admin console → Settings → Keys → API access token | Tailnet-wide and admin-grade: it can rewrite the policy file. Treat it like a root password. |
| `tag:homelab-svc` in `tagOwners` | ACL | See step 1. |
| Host carries `tag:homelab` | `modules/tailscale.nix` (`--advertise-tags`) | Already true for `liberty-prime`. |
| `jq`, `curl` | any machine on the tailnet | `dig` optional. |

```bash
export TS_API_KEY=tskey-api-...
export TAILNET=-                      # "-" = the token's own tailnet
export TS_DOMAIN=tail8255cc.ts.net    # homelab.tailnet.domain
export SVC_TAG=tag:homelab-svc
```

`-` is the documented shorthand for "the default tailnet of this token", which
is what you want; there is no reason to spell out the tailnet name.

## Step 1 — ACL (once, then never again)

Get the current policy, edit it, POST it back. The write is ETag-checked
optimistically: a stale `If-Match` is rejected instead of clobbering someone
else's change.

```bash
curl -sS -H "Authorization: Bearer $TS_API_KEY" \
  "https://api.tailscale.com/api/v2/tailnet/$TAILNET/acl" \
  -o acl.hujson -D acl.headers
```

Three edits, merged into whatever is already there:

```jsonc
{
  "tagOwners": {
    "tag:homelab":     ["autogroup:admin"],
    "tag:homelab-svc": ["autogroup:admin"]        // 1: the tag must be ownable
  },

  "grants": [
    {
      "src": ["autogroup:member"],                // 2: who may reach the services
      "dst": ["tag:homelab-svc"],
      "ip":  ["*"]                                // or ["tcp:443"] to be tighter
    }
  ],

  "autoApprovers": {
    "services": {
      "tag:homelab-svc": ["tag:homelab"]          // 3: nodes tagged homelab may host them
    }
  }
}
```

Tag selectors work in both `grants.dst` and `autoApprovers.services`, which is
the whole point: policy is written once and every future service inherits it.

Post it back. The `ETag` header comes back **already quoted** (`Etag:
"abc123"`), so pass it verbatim — adding another pair of quotes is a guaranteed
mismatch:

```bash
ETAG=$(grep -i '^etag:' acl.headers | awk '{print $2}' | tr -d '\r')

curl -sS --fail-with-body -X POST \
  -H "Authorization: Bearer $TS_API_KEY" \
  -H "Content-Type: application/hujson" \
  -H "If-Match: $ETAG" \
  --data-binary @acl.hujson \
  "https://api.tailscale.com/api/v2/tailnet/$TAILNET/acl" \
  -o /dev/null -w '%{http_code}\n'
```

`200` means saved. `412` means the file changed under you: delete
`acl.hujson`, re-fetch from step 1, re-apply the edits. Both HuJSON and plain
JSON are accepted; `application/hujson` is what the API itself serves.

The admin console (**Access controls → Edit**) is equivalent and is the
kinder path if you would rather not hand-edit JSON — same three blocks, then
**Save**.

## Step 2 — Create or update the Service

New services: **Services → Advertise → Define a Service** in the console is the
shortest path (name, `tcp:443`, `tag:homelab-svc`). The API below is the
scriptable equivalent, and the dependable way to add a tag to a service that
already exists.

`PUT` is create-or-update and the body *replaces* the definition, which is why
this is also how an existing untagged service gets tagged.

```bash
for name in miniflux grafana; do
  printf '%s ' "$name"
  curl -sS --fail-with-body -X PUT \
    -H "Authorization: Bearer $TS_API_KEY" \
    -H "Content-Type: application/json" \
    "https://api.tailscale.com/api/v2/tailnet/$TAILNET/vip-services/svc:$name" \
    -d "{\"name\":\"svc:$name\",\"comment\":\"$name\",\"ports\":[\"tcp:443\"],\"tags\":[\"$SVC_TAG\"]}" \
    -o /dev/null -w '%{http_code}\n'
done
```

- `ports` is always `tcp:443`, for every service. Tailscale terminates TLS; the
  backend port is a host-local detail and is not part of the service identity.
- The `:` in `svc:<name>` needs no escaping — it is a legal path character and
  the official clients send it raw.
- `--fail-with-body` matters: a rejected `PUT` otherwise looks like silence.

Confirm:

```bash
curl -sS -H "Authorization: Bearer $TS_API_KEY" \
  "https://api.tailscale.com/api/v2/tailnet/$TAILNET/vip-services" \
  | jq '.vipServices[] | {name, ports, tags, addrs}'
```

A healthy entry has `tags: ["tag:homelab-svc"]` and a VIP in `addrs`.

## Step 3 — Re-advertise on the host

This step is **not** optional and **not** satisfied by a service restart alone.
Approval is evaluated when a node advertises, and the daemon caches the
"approval required" answer; it does not re-check because the service object
changed. Clearing and re-adding the endpoint is what forces a new
advertisement.

```bash
ssh root@liberty-prime
tailscale serve clear svc:miniflux
tailscale serve clear svc:grafana
systemctl restart tailscale-serve-services.service   # re-runs every `tailscale serve`
tailscale serve status
```

`tailscale serve advertise svc:<name>` is **not** a substitute here: it exists to
bring back a *drained* endpoint, and is a no-op when the node is already
advertising the service, so it does not clear the cached "approval required"
state. Clearing the endpoint and letting the unit re-add it is what produces a
new advertisement.

`tailscale serve status` should list each URL with its `(svc:<name>)` marker and
the proxy target.

Then wait ~30–60 s (approval propagation, then certificate issuance) and check
the host's view:

```bash
tailscale status --json | jq -r '.Self.CapMap | keys[] | select(test("service"))'
```

Expect `service-host` and one `services/<name>` key per service. That means the
control plane has accepted this node as a host for them.

## Step 4 — Verify from a client

```bash
dig +short miniflux.$TS_DOMAIN
for u in miniflux grafana paperless pocket-id glance karakeep; do
  printf '%-10s ' "$u"
  curl -sS -m 20 -o /dev/null -w '%{http_code}\n' "https://$u.$TS_DOMAIN/"
done
```

Use GET, not `curl -I`. Some backends (Granian for Paperless, Pocket ID) do not
answer HEAD promptly, so `-I` times out against a perfectly healthy service —
a false negative that costs more time than the request saves.

Expect an A record and a `2xx` or `3xx`. Apps with a login page answer `302`
to `/login` at the root (Grafana, Paperless); follow redirects to see the `200`:

```bash
curl -sL https://grafana.$TS_DOMAIN -o /dev/null -w '%{http_code}\n'
```

A `302` with a real `location` header is success. A hang or a reset is not.

## Troubleshooting

| Symptom | Cause |
|---|---|
| `dig` returns nothing (NXDOMAIN) | Service object missing, or created but not yet approved by the auto-approver. Check step 2's list output first. |
| TCP connects, then TLS hangs or resets | Certificate is still being issued (seconds to ~1 min after first approval). Retry. |
| `curl` times out with a resolvable name | The service is missing its tag, so it matches neither the `tag:homelab-svc` grant nor the approver. Re-check `tags` in the list output. |
| Still failing after a correct tag | The host has not re-advertised — approval is never retroactive. Repeat step 3. |
| `curl -I` times out but GET works | Not a fault. Granian (Paperless) and Pocket ID do not answer HEAD promptly; verify with GET. |
| `tailscale ping <service-url>` says "no matching peer" | Expected, not a fault: Service VIPs are not peers. Use `nc -vz <vip> 443` or `curl`. |

## Adding the next app

1. `homelab.tailscaleServices.<name>.port = <local port>;` and a
   `nixos-rebuild switch` (the unit advertises every entry in one pass).
2. `PUT` the service object as in step 2 — new name, same `$SVC_TAG`.
3. `tailscale serve clear svc:<name>` then restart the unit (step 3).

No ACL change, ever, as long as the tag stays `tag:homelab-svc`.

## Removing an app

Drop the Nix entry, then `tailscale serve clear svc:<name>` on the host, then
`DELETE /api/v2/tailnet/-/vip-services/svc:<name>`. Deleting the object does
not clear the host's local endpoint, so do both or the `tailscale serve` config
quietly outlives the service.

## Why not the CLI?

`tailscale` cannot do steps 1 or 2 from the node: there is no `tailscale
service create`, and tags come only from `tailscale up
--advertise-tags=...` (which restates *all* non-default flags) or the console.
`tailscale set` has no tag flag. `tailscale serve` writes local prefs and exits
`0` even when the Service does not exist, so a "successful" advertise proves
nothing about the service — only the step 2 listing does.
