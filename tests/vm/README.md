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

## Rule: every declared secret needs a fixture entry

A secret declared in `sops.secrets.<name>` but absent from whatever sops
file is in play fails at **activation**, not at eval time. That means
`nix flake check --no-build` will happily pass while the VM test (or the
real host) dies during boot.

The fixture is encrypted to the committed throwaway key only:

```
SOPS_AGE_KEY_FILE=tests/vm/fixtures/test-age-key.txt sops tests/vm/fixtures/secrets.yaml
```

When adding a module that declares a secret to a VM test, add the dummy
value here in the same commit. Secrets consumed only by modules a test
doesn't import (e.g. a host-only module with its own secrets) don't need an
entry.

Neither the fixture nor these tests touch the real host's secrets — those
live in `hosts/liberty-prime/secrets.yaml`, encrypted to the host's
SSH-host-key-derived age key plus the recovery key in `.sops.yaml`.
