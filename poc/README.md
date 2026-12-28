# AmisAd proof of concept

AmisAd uses the Yuruna test runner for 10 scenarios.
See the [design](../plan/design.md), [scenarios](../plan/scenarios.md) and [service contracts](contracts/service-behavior.md).

## Build

Use Bazel 9.3.0 or later and Rust with Cargo 1.99.0 or later.
For Node.js 20, use 20.19 or later.
For other supported versions, use 22.12 or later.
Use npm and Flutter to build the applications.

1. From `poc/`, run `pwsh build/Test-AmisAdToolchain.ps1`.
2. Run `pwsh build/Invoke-AmisAdBuild.ps1`.
3. If you need local Docker images, start Docker.
   Run `pwsh build/New-AmisAdContainerImage.ps1`.

## Tests and demonstrations

- [Prepare the lab and run the tests](test.md).
- [Run a demonstration in a browser](demo/README.md) or [use the command line](demo.md).
- See the [accounts](usernames.md) for the 4 virtual machines.

For the folders, build options and results of each scenario, see [the technical details](read.more.md).
The [software inventories](../docs/sbom/README.md) list the dependencies.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
