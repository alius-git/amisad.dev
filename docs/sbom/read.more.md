# Software inventory

[Inventory files and update commands](README.md)

SPDX uses the ISO/IEC 5962:2021 format.
CycloneDX follows ECMA-424, second edition.
SWID uses the XML vocabulary for software identification from 2015.
Each inventory has all 3 formats.

## What the inventory establishes

The repository inventory uses the Cargo workspace, npm manifest and lockfiles for Cargo and npm.
It also uses the Flutter declarations, Bazel versions for modules and tools, and base images from Dockerfiles.
The host and guest inventories use the software names in the setup and deployment scripts.
These include Rust, Bazel and the NATS server.
The inventories cannot show which packages a machine has.

The tool reads the files in the checkout.
It does not install packages, read registries, examine container contents or make lockfiles.
Cargo and npm lockfiles supply the versions, relations and checksums.

Git does not track the Flutter lockfile or the Android files that Flutter creates.
Thus, the inventory does not give the specific packages from Pub and Gradle.
The same limit applies to indirect dependencies from Bazel and operating system packages in containers.
Version ranges and image tags can refer to different versions.
See the notes about completeness and the source references in each inventory.

## Compare versions

Before the tool replaces a file, it saves the last version with the suffix `.previous`.
There is no previous version for a new file.
The tool does not write a file again if the contents are the same.

From the repository root, use this command to compare the guest inventories.

```sh
git diff --no-index docs/sbom/guests.spdx.json.previous docs/sbom/guests.spdx.json
```

## Before a commit

The Git hook `tools/githooks/pre-commit` uses the source files in the Git index to update the 3 inventories.
It adds changed files and their `.previous` copies to the index.
The hook does not use the network for this operation.

To use the hook in a clone, run this command.

```sh
git config core.hooksPath tools/githooks
```

To update the inventories and the Git index directly, run this command.

```sh
python tools/Sync-Sbom.py --update --staged --stage
```

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.

Last review: 2026.11.08

Back to [amisad.dev](../../README.md).
