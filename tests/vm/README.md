# VM tests

`nixosTest` checks, run via `nix flake check` on `x86_64-linux`. This repo's
development machine (Apple Silicon Mac, no Linux builder configured) can't
build/run these locally — they run in CI (`.github/workflows/ci.yml`) on a
Linux runner instead. `nix eval .#checks.x86_64-linux.<name>.drvPath` still
works locally and catches wiring/eval errors without needing to build.

- **secrets-decrypt.nix** — boots `modules/secrets.nix` with a throwaway
  age key (`fixtures/test-age-key.txt`, safe to commit — it only decrypts
  `fixtures/secrets.yaml`, which holds dummy values), asserts the decrypted
  secret exists at `/run/secrets/*` with the expected contents and `0400
  root` permissions.

- **observability.nix** — boots `modules/observability` (plus
  `modules/tailscale-serve.nix` for the `tailscaleServices` option it
  assigns, *not* `modules/tailscale.nix` — that would start the tailscale
  daemon and need an authkey). Covers what eval can't:
  - activation of all four observability secrets (`grafana-secret-key`,
    `grafana-admin-password`, and the two webhook URLs that reach Alertmanager
    through the `alertmanager-env` sops template, `discord-webhook-url` and
    `healthchecks-ping-url`);
  - Grafana serving `/api/health`, with both provisioned dashboards
    (`liberty-prime` and `hermes`) readable over the API as admin and
    containing the current revision's panels;
  - Prometheus scraping `up{job="node"}` and having loaded the `alerts.yml`
    rules, including the Hermes gateway alerts;
  - Alertmanager accepting its env-substituted config (the `$DISCORD_WEBHOOK`
    and `$HEALTHCHECKS_PING` placeholders are only valid after `envsubst`, so
    nothing at build time checks it);
  - a direct Loki push/query round-trip, and then a journal entry pushed by
    Alloy that is queried back *through its promoted `unit` label* — the
    assertion that the relabel rules in the Alloy config actually landed;
  - an OTLP/HTTP metric posted to Alloy's receiver and read back from
    Prometheus — the receiver → `otelcol.exporter.prometheus` →
    `prometheus.remote_write` path, plus the remote-write receiver flag;
  - the Loki ruler having loaded its LogQL rules, including
    `HermesLogPipelineSilent`;
  - the smartctl exporter unit running and being scrapeable (QEMU disks give
    it no SMART data, so only the scrape is asserted).

- **pocket-id-sso.nix** — boots `modules/pocket-id.nix` plus
  `modules/tailscale-serve.nix` (again without `modules/tailscale.nix`), runs
  the OIDC client reconciler, and asserts it creates the declared client and
  does not rotate or duplicate the secret on a second run. It also fails on any
  unit left in `systemctl --failed`.

Grafana's sops secrets are what make the module's `$__file{}` settings resolve
at startup, so a broken secrets path fails this test at activation rather than
at eval time.

All three tests run in CI only (see above); locally they are eval-checked with
`nix eval .#checks.x86_64-linux.<name>.drvPath`.

## Rule: every declared secret needs a fixture entry

A secret declared in `sops.secrets.<name>` but absent from whatever sops
file is in play fails at **activation**, not at eval time. That means
`nix flake check --no-build` will happily pass while the VM test (or the
real host) dies during boot.

The fixture is encrypted to the committed throwaway key only and currently
holds `tailscale-authkey`, the observability dummies (`grafana-secret-key`,
`grafana-admin-password`, `discord-webhook-url`, `healthchecks-ping-url`), and
the Pocket ID dummies (`pocket-id-encryption-key`,
`pocket-id-static-api-key`, `test-oidc-client-secret`):

```
SOPS_AGE_KEY_FILE=tests/vm/fixtures/test-age-key.txt sops tests/vm/fixtures/secrets.yaml
```

When adding a module that declares a secret to a VM test, add the dummy
value here in the same commit. Secrets consumed only by modules a test
doesn't import (e.g. a host-only module with its own secrets) don't need an
entry.

To re-encrypt (keep the plaintext outside the repo so it can never be staged
by accident; `--filename-override` is required because `.sops.yaml`'s
creation rule matches the *fixture* path, not the plaintext's):

```
sops --encrypt --filename-override tests/vm/fixtures/secrets.yaml \
  /outside/the/repo/plaintext.yaml > tests/vm/fixtures/secrets.yaml
```

Neither the fixture nor these tests touch the real host's secrets — those
live in `hosts/liberty-prime/secrets.yaml`, encrypted to the host's
SSH-host-key-derived age key plus the recovery key in `.sops.yaml`.
