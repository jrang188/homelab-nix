# Runbook: deploy trigger from GitHub Actions

`publish-liberty-prime` in `.github/workflows/ci.yml` pushes the checked
commit to `deploy-liberty-prime`; `trigger-liberty-prime` then asks the host to
start `nixos-upgrade.service` instead of waiting for the 15-minute timer. The
runner never holds a key and never names a revision: it joins the tailnet as
`tag:ci-deploy`, logs in as the `ci-deploy` account (`modules/ci-deploy.nix`),
and that account's one-entry sudo rule starts the unit, which resolves
`deploy-liberty-prime` itself.

The tailnet half lives in `../opentofu-infra/terraform/tailnet/`: the policy
rule, the tag, and the identity itself. What remains here is copying two public
values into repository secrets. Do it in this order.

## 1. Tailnet

The policy (`policy.hujson`: `tagOwners` plus an `ssh` `accept` rule from
`tag:ci-deploy` to `tag:homelab` as `ci-deploy`) and the identity
(`federated_identity.tf`) are both in
`../opentofu-infra/terraform/tailnet/`. Apply before setting the secrets —
Tailscale SSH authorises at connect time and a missing rule is a plain
"permission denied", not a hint.

```sh
cd ../opentofu-infra/terraform/tailnet
tofu init -backend-config=backend.hcl   # credentials per that repo's AGENTS.md
tofu apply
tofu output -json ci_federated_identity
```

The identity is issued for `repo:jrang188/homelab-nix:ref:refs/heads/main`
only. A pull request from a fork shares the repository name but not that
subject, so it cannot mint a `tag:ci-deploy` node even if it edits the
workflow.

## 2. Repository secrets

Repo → **Settings → Secrets and variables → Actions**:

- `TS_OAUTH_CLIENT_ID` — `client_id` from the output
- `TS_AUDIENCE` — `audience` from the output

Neither value is sensitive; they live in repository secrets because they are
settings the workflow reads, not credentials to protect.

Until both exist the job skips itself with a warning rather than failing every
`main` push; the timer still deploys. That is the intended state before this
runbook is done, so a red `trigger-liberty-prime` means something else.

## Verifying a run

On `liberty-prime`:

```sh
journalctl -u nixos-upgrade.service -n 50 --no-pager
systemctl list-timers nixos-upgrade.timer
```

A triggered run starts with `Deploying deploy-liberty-prime at <sha>`, or exits
silently when that revision is already the running system. Compare the
timestamp with the CI run: a gap of minutes rather than a quarter hour is the
whole point.

Check the account is still boxed in. A tailnet member cannot log in as
`ci-deploy` (the policy only grants `autogroup:nonroot`, i.e. their own
username), so do this from your root session:

```sh
sudo grep ci-deploy /etc/sudoers
# expect one rule ending in:
#   NOPASSWD: /run/current-system/sw/bin/systemctl start --no-block nixos-upgrade.service

sudo -u ci-deploy sudo -n true                                     # must say: a password is required
sudo -u ci-deploy sudo -n systemctl stop nixos-upgrade.service     # must say: a password is required
```

## Failure modes

- **Job fails at `tailscale ssh` with permission denied.** The `ssh` rule or
  the tag ownership is not applied, the node did not come up tagged, or the
  federated identity's subject does not match `main`. The runner's
  `tailscale status` in the job log names the tag it actually got.
- **Job succeeds but nothing happens.** Either the unit was already running
  (the trigger is a no-op, not a queue — the next tick picks up the newer
  commit) or `/run/nixos-upgrade/applied` already recorded this revision.
  Check the journal before assuming the trigger is broken.
- **`sudo: a password is required`.** The sudoers entry is a full argv match;
  changing the command in `ci.yml` (argument order included) requires the same
  change in `modules/ci-deploy.nix`. The host must also be on a generation
  built after that change.
- **Host offline.** Nothing retries. The 15-minute timer is the fallback, and
  it is why the trigger is additive rather than a replacement.

## Revoking

Delete the federated identity in the console, or remove
`tailscale_federated_identity.homelab_nix_ci` from
`../opentofu-infra/terraform/tailnet/federated_identity.tf` and `tofu apply`.
Existing ephemeral nodes are removed when their job ends, and no new
`tag:ci-deploy` node can join even if the repository secrets are still set.
