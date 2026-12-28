# Changelog

The Yuruna framework deploys the AmisAd demonstration and proof of concept as a project.
The version for each entry identifies the applicable Yuruna release for the tests.
AmisAd does not have a different release sequence.
See [yuruna/docs/CHANGELOG.md](https://github.com/alissonsol/yuruna/blob/main/docs/CHANGELOG.md) for changes to the framework.

## 2027.01.01

- **Dependency upgrades.** The k8s workload script uses Distribution 3 for its local
  registry and keeps the registry data. The NATS Server version is 2.15.4.
- **Also in this release.** The seller service does not accept a 409 answer from the ledger
  as a settlement confirmation. The guest scripts stop if the account has no home folder.
  The lab scripts refuse unknown options. The script versions and inventories use
  Yuruna release `2027.01.01`.

## 2026.11.08

- The k8s workload script runs its local registry as `registry:2.8.3`,
  published on `127.0.0.1` only, and the k8s, NATS and build-tool steps wait
  out a GitHub release outage of about half an hour.
- Contract tests cover expired retries, unreadable bodies and rows, and the
  stall report; `poc/test.md` says the unreadable-row case needs `psql`.

## 2026.11.05

- Licensed under the Yuruna License (LICENSE.md), which every file's license
  pointer already named, in place of the MIT License text.

## 2026.10.18.2

- The lab scripts do a storage check before they make or start VMs.
  They keep the startup data for each VM.
  If a disk is full, the scripts stop without a resource retry.
  They keep the initial error codes and the stage with the error.

## 2026.10.18.1

- Core deployment imports the ten service images in one archive, sharing their
  common base layers. Restore readiness retains its API, current-boot Flannel,
  rollout and NodePort gates while bounding HTTP requests, polling startup gates
  more frequently and avoiding duplicate successful probes.
- The core->edge demo SSH key is generated inside vm-core and its private half
  never leaves that VM. Earlier versions generated the pair on the host under the
  status service's served `handoff/` directory and had the guests download it, so
  anything that could reach the status port could read the private key. The lab
  drivers now delete a key left there and hand the edges only the public half over
  the harness SSH channel, replacing any older `amisad-demo` entry. Treat a key an
  earlier run created as exposed: rebuild a long-lived VM that trusts it, or remove
  the `authorized_keys` line ending in `amisad-demo`. See `poc/usernames.md`.
- Guest scripts verify what they download before they extract, install or run it.
  The project tarball, `poc/db/schema.sql` and the stash binaries tarball are
  checked against SHA-256 values carried in the launch command (computed on the
  host by the framework's `digest` extension; the binaries' digest is read from the
  build VM), an absent digest fails closed, and `AMISAD_ALLOW_UNVERIFIED=1` is the
  loud override for a hand run. `rustup-init`, `bazelisk` and the NATS server are
  pinned to a release and its publisher SHA-256 instead of being piped into a shell
  or taken from `latest`. See `poc/test.md`, "Verified nested downloads".
- `poc/test/nats_installer_contracts.py` now runs under Git Bash as well as on
  Linux, and `poc/test/download_contracts.py` holds the verification contracts.

## 2026.10.04

- Shared HTTP helpers moved out of the two demo servers into
  `poc/demo/AmisAd.DemoHost.psm1`, which both already imported.
- PowerShell now has the same PSScriptAnalyzer rule set as the framework repo,
  so a finding is caught here rather than on the machine running the demo.
- The lab driver writes its per-stage logs into the running cycle's folder
  instead of the system temp dir, so the only record of each stage's
  provisioning half -- base-image check, VM creation, first boot, none of which
  reach a sequence transcript -- ships with the cycle's other artifacts. A run
  outside a cycle still uses `<temp>/amisad-tests`.
- `test/test.runner.yml` lists only its `sequences:`. The pool-control Pools
  page assigns the Framework URL and Project URL together; a pool runs this
  project when its Project URL points at this repository.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.

Last review: 2027.01.01

Back to [amisad.dev](../README.md) - [Yuruna](https://yuruna.com)
