# amisad.dev
AmisAd development

## Planning documents

- [personas.md](plan/personas.md) gives the 11 user roles and the work for each role.
- [applications.md](plan/applications.md) gives the functions and design of each application and the services that it uses.
- [scenarios.md](plan/scenarios.md) gives the 10 test scenarios in the sequence `P0`, `P1`, `P2`. It identifies the roles and components for each test.
- [design.md](plan/design.md) gives the software, lab configuration, simulations, and plans for changes. See the [diagrams](plan/design/README.md).

## Proof of concept

The [proof of concept](poc/README.md) includes the Bazel and Cargo workspace,
service contracts, deployment configuration, and the Yuruna lab setup.
The [test guide](poc/test.md) gives the automation and topology.
The [test record](poc/STATUS.s001.fulfillment.md) gives the results for
the automatic test of `s001.fulfillment` on 2026-07-19.

### Storage on Hyper-V

The file [host-storage.requirements.json](test/host-storage.requirements.json)
gives the storage admission policy. For a new topology on one volume,
the minimum available space is **86 GiB**. The table gives the parts of this estimate.

| Space | Function |
| --- | --- |
| 20 GiB | Memory for the core VM (12 GiB) and 2 edge VMs (4 GiB each) while they run together. |
| 64 GiB | Space for disk and checkpoint growth on all 4 VMs (16 GiB each). |
| 2 GiB | Reserve for the volume. |

The 16 GiB for each VM is an estimate. Disk and checkpoint growth can be more than 16 GiB.
The build VM stops before the other 3 VMs start together.
Thus, the 20 GiB does not include memory for the build VM.

During provisioning, Hyper-V starts one VM at a time.
Before the VM files move to their destination, the default configuration volume
must have 12 GiB available for memory.
If the 2 paths use one volume, use the larger of the 2 memory requirements.

If the paths use different volumes, each volume must have sufficient space.
For each volume with a space requirement, the policy adds a reserve of 2 GiB.
If the volume is only for provisioning, it must have 14 GiB available.
This estimate includes 12 GiB for memory and the 2 GiB reserve.
Space on a different drive cannot supply the difference.

If the framework has the policy, it does a storage check before a cycle.
Drivers without this function can run. They record that they cannot do the check.
`Initialize-AmisAdLab.ps1` also does a check before provisioning.
Before the last start, the script does the memory check again.
It does not add the disk allowance again for VMs that the script prepared before.

If a VM does not start, the stage logs keep the storage data.
There is one directory for diagnostics for each applicable VM.

## Software inventory

The [SBOM](docs/sbom/README.md) gives the software inventories for the
repository, host, and guest in SPDX, CycloneDX, and SWID formats.

Before a commit, `tools/githooks/pre-commit` does a check of the source
metadata in the Git index.
If `pwsh` or `Test-SourceMetadata.ps1` is missing, the hook gives a warning and continues without this check.
The hook also updates the inventories.
The `tools/githooks/commit-msg` hook refuses a commit message that contains a credit for a tool.
The hooks run only in a clone with `git config core.hooksPath tools/githooks`.
The host installation scripts enable the hook only in the framework repository.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026 by Alisson Sol et al.
