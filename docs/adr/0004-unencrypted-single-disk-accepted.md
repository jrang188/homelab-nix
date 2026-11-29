# 4. Unencrypted single disk, no backups

## Status

Accepted (2026-11-28).

## Context

`liberty-prime` has one 512 GB SSD, partitioned by `disko.nix` as a 1 GB
ESP plus a single ext4 root — no LUKS, no swap, no second disk. The CPU
(i5-4570T, Haswell) has no TPM 2.0, so full-disk encryption would mean a
passphrase at every boot or a dropbear initrd unlock that needs another
machine on the LAN. Either breaks or complicates unattended
`system.autoUpgrade` reboots, which is the host's entire lifecycle
mechanism.

There is also no backup mechanism: no restic, no `pg_dump` job, no offsite
copy. App data (documents, finance, feeds) will exist in exactly one place
as it accumulates.

## Decision

Accept both risks deliberately:

- **No disk encryption.** The host boots unattended and reboots
  unattended.
- **No backups.**

## Consequences

- Physical access to, or removal of, the disk exposes all app data *and*
  every sops-encrypted secret, because the host's age key is derived from
  its SSH host key on that same disk. The `sterling_mbp` recovery key in
  `.sops.yaml` is what prevents a dead disk from making the secrets
  unrecoverable — its private half must stay in 1Password.
- Disk failure, filesystem corruption, or an accidental `rm` is total data
  loss. There is no restore procedure because there is nothing to restore
  from.
- Revisit this ADR, don't patch around it: if backups or encryption are
  wanted later, they are a decision with their own ADR. The cheap moment
  for LUKS was before the first data app; after that it requires a wipe.
- Any future host with a TPM 2.0 should get TPM-bound LUKS rather than
  inheriting this decision by default.
