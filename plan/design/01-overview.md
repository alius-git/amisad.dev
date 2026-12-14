# POC overview

> One sentence: the seven top-level blocks of the AmisAd POC and the lab nodes they deploy to.

See [../design.md](../design.md#9-diagrams). Dashed = designed, not built.

## Level-1 components

```mermaid
flowchart TD
    buyer["Buyer clients<br/>Buyer CLI - Android buyer app"]
    web["AmisAd web app<br/>7 workspace routes"]
    core["Application services<br/>seller - resource - ads - insights - platform - audit - connect"]
    found["Foundation services<br/>fabric-coordinator - identity-mock - ledger-svc"]
    edge["Edge runtime<br/>match environments"]
    data["Data plane<br/>PostgreSQL - NATS JetStream"]
    yuruna["Yuruna test runner<br/>provision - deploy - sequences"]

    buyer -->|"tokens - need envelopes - consent - order status"| found
    web -.->|"REST /v1"| core
    core -->|"catalog - orders - policies"| data
    found -->|"three hash-chained ledgers"| data
    found -->|"fetch offers + campaigns - create orders - attribution - disclosure"| core
    core -->|"offer published - settlement confirmed - aggregate contributions"| found
    found -->|"allocate - route envelope, offers, campaigns"| edge
    edge -->|"match record - attestation - settlement instruction"| found
    edge -->|"slice telemetry"| core
    yuruna -->|"provisions & verifies"| core
    yuruna --> edge
    yuruna -->|"drives every buyer path"| buyer
```

| Block | Realization | Defined in |
|-------|-------------|-----------|
| Buyer clients | `buyer-client`, a headless Rust CLI, is the scenario driver and the only holder of individual data; the side-loaded Flutter app carries the same path for the by-hand demo | [02-buyer.md](02-buyer.md) |
| AmisAd web app | React + TS, one build, seven module routes -- a shell whose workspaces are placeholders, not deployed to the cluster | docs 3-9 |
| Application services | Seven Rust services, one Cargo workspace | docs 3-9 |
| Foundation services | Coordinator, mock token issuer, three hash-chained ledgers | [../design.md](../design.md) section 4 |
| Edge runtime | Stateless Rust binary on edge VMs; one attested environment per dispatch | [../design.md](../design.md) section 2 |
| Data plane | One PostgreSQL (schema per service) for the ledgers, the seller store and the resource-svc allocation policies; NATS JetStream provisioned, its subjects still carried as direct HTTP notifies | [../design.md](../design.md) section 1 |
| Yuruna test runner | VM provisioning, deployment, s001...s010 as sequences | [../scenarios.md](../scenarios.md) |

## Deployment topology

```mermaid
flowchart LR
    dev-host["Dev host runner"]
    vm-build["Build VM - Rust toolchain"]
    stash-service["Stash service VM"]
    vm-core["Cluster VM - kubeadm cluster"]
    vm-edge-a["Region A edge VM"]
    vm-edge-b["Region B edge VM"]
    test-device["Test mobile device"]

    dev-host -->|"provision - deploy - assert"| vm-core
    dev-host --> vm-build
    dev-host --> vm-edge-a
    dev-host --> vm-edge-b
    vm-build -->|"architecture-specific binary archive (scp)"| stash-service
    stash-service -->|"architecture-specific binary archive (HTTP)"| vm-core
    test-device -->|"lab LAN - NodePorts, by-hand demo"| vm-core
    vm-core -->|"allocations"| vm-edge-a
    vm-core --> vm-edge-b
```

Two edge VMs are the minimum honest topology (see [../design.md](../design.md) section 2): s004.failover asserts a jurisdiction-restricted allocation choosing the compliant region, and s009.suppression asserts one region above and one below the anonymity threshold. The edge VMs hold no state -- a reboot is indistinguishable from a fresh provision, and `slice-runtime` is delivered to them per scenario run.

**The build VM compiles the code. The cluster VM runs it.** Only the build VM holds a Rust toolchain: it produces the release binaries once per run and publishes them to the lab's stash service, and the cluster VM downloads that tarball, builds thin images from it, and deploys the ten services. The cluster VM therefore never carries a compiler, which is what keeps it shaped like a production node.

Each lab node is one box; the stash service runs on its own VM -- started on this host, shared by a pool, or at an address the operator states -- so it is drawn as a seventh box. What runs on each node:

- Dev host: the Yuruna test runner and the host service.
- Build VM: the Rust toolchain and Bazel, running the Bazel gate, `cargo test` and `cargo build --release`.
- Cluster VM: a kubeadm cluster with the 7 app services plus fabric-coordinator, identity-mock and ledger-svc; PostgreSQL and NATS JetStream (idle) run there as host services.
- Region A edge VM and region B edge VM: `slice-runtime` plus the attestation simulator, one region each.
- Test mobile device: the side-loaded Android buyer app.

Services are reached on NodePorts 30080-30089 (there is no ingress in the POC), and PostgreSQL and NATS are host services on vm-core rather than in-cluster workloads; pods dial PostgreSQL over the node network, and no service dials NATS yet.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026 by Alisson Sol et al.

[Design](../design.md) | [Design overview](README.md)
