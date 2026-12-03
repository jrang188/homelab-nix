# liberty-prime

The homelab's single physical host: a mini PC (4-core i5-4570T, 16 GB RAM,
512 GB SSD) running plain NixOS. Installed and live. This file is kept for
reinstall and secrets work.

## Reinstall from scratch

1. **`disko.nix`** — `disk.main.device` is
   `ata-T-FORCE_512GB_TPBF2406260010212013`. Check it still matches
   (`ls -l /dev/disk/by-id/`) before wiping anything.
2. **Secrets** — `secrets.yaml` is encrypted to this host's
   SSH-host-key-derived age key, which doesn't exist until after the
   install. Sequence on a rebuild: install first, then re-create
   `secrets.yaml` from the recovery key (below) and re-encrypt to the new
   host key.
3. **Install**:

   ```
   nix run github:nix-community/nixos-anywhere -- \
     --flake .#liberty-prime root@<installer-ip>
   ```

4. **Tailnet name and tag** — `modules/tailscale.nix` sets
   `--hostname=liberty-prime` via `extraSetFlags` and `tag:homelab` via
   `extraUpFlags`. The tag must exist under `tagOwners` in the ACL before
   the node advertises it; a tagged node cannot be owned by a user, so a
   fresh install joins already tagged. `tailscale set` cannot change tags,
   so retro-fitting a tag means `tailscale up --advertise-tags=tag:homelab`
   or the admin console.

## Secrets

Everything lives in `secrets.yaml` in this directory. Edit with:

```
sops hosts/liberty-prime/secrets.yaml
```

Recipients are in `.sops.yaml`: this host's key (derived from
`/etc/ssh/ssh_host_ed25519_key`) and the `sterling_mbp` recovery key, whose
private half is in 1Password. The recovery key is the reason a dead SSD
doesn't lose every secret in the repo — keep it there.

Current keys:

- `tailscale-authkey` — reusable, non-ephemeral; consumed by
  `modules/tailscale.nix`.
- `grafana-secret-key`, `grafana-admin-password` — Grafana's signing key and
  admin login, read via `$__file{}`.
- `miniflux-admin-user`, `miniflux-admin-password` — Miniflux's first admin,
  rendered into an env file by a sops template.
- `paperless-admin-password` — Paperless's initial superuser password, read by
  `LoadCredential`. Editing it later does **not** change an existing password;
  use `paperless-manage changepassword admin`.
- `pocket-id-encryption-key` — 32 bytes of base64 that encrypt Pocket ID's
  signing material. Losing it means re-registering every OIDC client.
- `discord-webhook-url` — Alertmanager's Discord receiver; still the
  `REPLACE_ME` placeholder until a real webhook is pasted in.

There is no GitHub token: the repo is public, so `system.autoUpgrade` fetches
the flake anonymously.

To rotate the host's own key (e.g. after a reinstall that generates a new
SSH host key):

```
ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub
# replace the liberty_prime anchor in .sops.yaml, then:
sops updatekeys hosts/liberty-prime/secrets.yaml
```

## Upgrades

Each successful `main` run in GitHub Actions publishes the checked commit to
`deploy-liberty-prime` and then asks the host to apply it immediately over
Tailscale SSH (the `trigger-liberty-prime` job, as `ci-deploy`). The host still
checks that branch every 15 minutes, which is the fallback if the trigger could
not reach it. Changes that require a reboot are staged for boot; automatic
reboots wait for the 03:00–05:00 window in the host's local time.

The trigger's tailnet half — the `tag:ci-deploy` rule and its federated
identity, both in `../opentofu-infra/terraform/tailnet/` — and the two
repository secrets are in
[`docs/runbooks/ci-deploy-trigger.md`](../../docs/runbooks/ci-deploy-trigger.md).
Until they exist, the job skips with a warning and everything behaves as
before.

To bootstrap on a host still running the old weekly timer, wait for the first
successful `publish-liberty-prime` job on `main`, then run this once as root
on the host:

```sh
nixos-rebuild switch --flake github:jrang188/homelab-nix/deploy-liberty-prime#liberty-prime --refresh --no-update-lock-file
```

To check the schedule and the commit selected by the last run:

```
systemctl list-timers nixos-upgrade.timer
journalctl -u nixos-upgrade.service -n 50
```

`systemctl start --no-block nixos-upgrade.service` starts a check immediately.
If you need to roll back before a fix is published, stop
`nixos-upgrade.timer` and let any in-progress upgrade finish before running
`nixos-rebuild switch --rollback`, so the timer doesn't reapply the bad revision.

If the timer was stopped by hand, `systemctl start nixos-upgrade.timer`
re-arms it. `systemctl mask` does not work on NixOS (`/etc/systemd/system`
is a read-only symlink into `/etc/static`).

## No backups, no encryption

See [ADR 0004](../../docs/adr/0004-unencrypted-single-disk-accepted.md).
Data on this machine exists in exactly one place. That is a decision, not
an oversight.
