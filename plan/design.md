# AmisAd POC — Master Design

**Related documents** — [personas.md](personas.md), [applications.md](applications.md), [scenarios.md](scenarios.md) and the diagrams in [design/](design/).
See the index in [section 9](#9-diagrams).

The AmisAd proof of concept (POC) includes 8 applications and 4 shared foundations.
The POC runs on local VMs and test devices.
Yuruna runs the 10 verification scenarios.
The design uses the same contracts for the POC and for the full system in the cloud and on mobile devices.

---

## 1. Decisions locked

| Decision | Selection | Function |
|----------|--------|----------|
| Backend language | **Rust** in one Cargo workspace | The services and the edge use the same tools. Small static binaries are a design objective for the edge. The prototype uses the HTTP server in `amisad-common`. The plan includes Actix Web, as in Ordem, for a subsequent version. |
| Mobile app | **Flutter** | For the POC, the operator installs the Android app directly. The plan uses the same code for Android and iOS. For offline operation, the full app will keep personal data in an encrypted vault. |
| Web interfaces | **AmisAd web app** with React, TypeScript and Vite | One application has 7 workspaces. The design uses the same tools for all 7 interfaces. The cluster will supply the static files. |
| Code location | **`amisad.dev/poc/`** | The path identifies the prototype. The same repository contains the code and the plans. |
| Kubernetes | **kubeadm** with one node in a VM | The cluster uses standard Kubernetes and containerd. The deployment script imports the container images directly into containerd. The cluster can run without the functions of a cloud provider. The services use NodePorts 30080 to 30089. The POC has no ingress. |
| Database | **PostgreSQL** | The cluster VM runs one PostgreSQL instance as a host service. The pods use the network of the node to connect to it. Each service with persistent data has a schema. PostgreSQL is the only database. The application role cannot use `UPDATE` or `DELETE` on the ledger chains. |
| Events | **NATS JetStream** | The cluster VM runs one broker as a host service. The POC sends HTTP notifications directly. In `s007.inventory`, the receiver ignores duplicates. The plan uses persistent streams for the same events and for replay. See section 4. |
| Identity | **identity-mock** | This service simulates Identity & Verification. It gives the caller an opaque bearer token and keeps the actor and class for token verification. The plan includes JWT encoding, token expiration, control by class and identity federation with carriers. |
| API | REST and JSON at `/v1` | The OpenAPI contracts in `poc/contracts/` give the API version. They are the reference for compatibility checks. |

## 2. POC topology

Yuruna controls the 4 VMs from the development host.
The lab also uses a stash service.
See the diagrams in [design/01-overview.md](design/01-overview.md).

| Node | Role |
|------|------|
| **Dev host** | The development host runs the Yuruna test runner and the host service. It prepares the VMs with Hyper-V, KVM or UTM. |
| **Stash service** | The lab can start a Yuruna stash VM on this host or use one in a pool. The operator can also supply the address of a service. The service sends the binary archive from the build VM (`amisad-build`) to the cluster VM (`amisad-core`). |
| **Build VM** | The VM has the Rust tools and Bazel. It does the Bazel check and runs the tests. For each run, it compiles the workspace one time for the release. It sends the archive for the target architecture to the stash service. |
| **Cluster VM** | The Kubernetes cluster runs 7 application services and the shared services. The VM also runs PostgreSQL and NATS. It has no Rust tools and does not compile the source. |
| **Edge VM in region A**, **edge VM in region B** | Each VM runs `slice-runtime`. An edge is an endpoint in a region. The registration in `resource-svc` gives the region, endpoint, and capacity. |
| **Test mobile device** | The operator installs the Android buyer app directly on the device for a manual demonstration. The app connects to the cluster VM through the lab LAN. The automated tests do not use this device. |

As on a production node, the cluster VM receives binaries.
It makes a small container image for each service from these binaries.

For `s004.failover`, a minimum of 2 edge VMs is necessary.
The allocation policy limits the selection of a region.

For `s009.suppression`, the test uses data for 2 regions on the cluster VM.
The number of needs in one region is above the anonymity threshold.
The number in the other region is below it.

If a test uses an edge VM, the script copies `slice-runtime` to that VM with SSH.
For each correct request to `POST /v1/environments`, the process creates one **match environment**.
The process simulates attestation. After execution or an abort, it destroys the match environment before it sends the response.
The same process can receive the next request.

The edge VM has no database, persistent volume, or queue for matches.
After a restart, `slice-runtime` has no records of previous matches in memory.
The plan for a subsequent version includes hardware isolation.

## 3. Application inventory

The POC includes each application in [applications.md](applications.md).
Scenarios `s001` to `s010` include checks of all 8 applications.
A test must use the applicable implementation for each function that it examines.

| Application | POC functions | User interface |
|-------------|---------------|----------------|
| AmisAd/buyer | The Rust CLI (`buyer-client`) and the Flutter app use the same contract. The CLI does the buyer, delegate and consent operations in the scenarios. The app sends a need and shows the match and order status. | CLI for automation and Android app for manual demonstrations |
| AmisAd/seller | `seller-svc` keeps the offer catalog, inventory and order states. It sends settlement confirmation and shows the demand outlook. | Web workspace |
| AmisAd/resource | `resource-svc` keeps the edge registry and allocation policies. It applies jurisdiction limits to placement and records telemetry and incidents. | Web workspace |
| AmisAd/ads | `ads-svc` has modes for campaigns and the creative studio. It keeps assets, controls the campaign budget and gives attribution reports. | Web workspace |
| AmisAd/insights | `insights-svc` applies a threshold to aggregate data. It supplies the workbench and publishes demand outlooks. | Web workspace |
| AmisAd/platform | `platform-svc` has operations cases and a support desk. Each disclosure has a time limit. | Web workspace |
| AmisAd/audit | `audit-svc` does checks of the chains, runs certification and identifies the location of a change. It can read the ledger but cannot write to it. | Web workspace |
| AmisAd/connect | `connect-svc` supplies contracts with versions, a sandbox for partners and credentials with limits on access. It keeps a copy of the order state. | Web workspace |

The 7 web workspaces have routes in the POC.
The automatic tests use the services directly.

For an inventory update, `delta_ts` gives the **inventory source version** for an offer.
For the same version, `seller-svc` accepts the update again only if the stock is the same.
The service rejects a previous version or different stock for the same version with HTTP 409.

The buyer application uses `identity-mock` for a token.
The coordinator receives the need envelope and supplies shortlists, bookings,
notifications for each handle, and order status.
It sends consent and mandate records to `ledger-svc` with a buyer pseudonym.
The buyer client sends requests only to `identity-mock` and the coordinator.

The clients keep their data in memory.
The plan for a subsequent version puts the vault for personal data on the device.
The coordinator can keep an open need envelope in memory.
A match record includes the context that the buyer supplies.

## 4. Foundations realization

- **Matching Fabric** includes `fabric-coordinator` in the cluster and `slice-runtime` on the edge VMs.
  The buyer client puts the request in a **need envelope**, a JSON string.
  The coordinator does not parse the string. It sends the string to the match environment.
  The plan for a subsequent version includes encryption.
  The prototype does not encrypt the envelope.

  For a request from a delegate, the coordinator first examines the mandate (`s006`).
  If the mandate does not include the request, the coordinator rejects it. No match environment starts.

  For placement, `resource-svc` uses the allocation policy to select an edge for the coordinator.
  The coordinator sends the need envelope, offers, and active campaign data to this edge.

  The match environment reads the need envelope.
  For automatic closing, the outputs include a match record and a settlement instruction.
  For manual approval, the output is a shortlist.
  For each event, `slice-runtime` sends an attestation to the ledger and telemetry to `resource-svc`.
  The sequence is `created`, `attested`, `executed` or `aborted`, then `destroyed`.

- **Identity & Verification** uses `identity-mock` to supply opaque bearer tokens.
  The service keeps the actor and class for each token.
  For token verification, the service looks for the token in its list.
  The design has 4 actor classes: person, organization, delegate (bound to a principal) and workload.
  The contract does not limit the value. The POC uses only `person`.

  The prototype records the class without a check of class permissions.
  The coordinator uses the scope of the mandate to connect the delegate to the principal.
  For a connector, `connect-svc` supplies credentials for the grant from the seller.
  The production design changes the issuer and keeps the token contract.

- **Consent Ledger, Settlement Ledger and attestation log** use one Rust service, `ledger-svc`.
  Each of the 3 groups of PostgreSQL tables has a hash chain.
  The service inserts entries and calculates balances and views from them.
  For a dispute, it adds an adjustment that identifies the case.
  The initial entries stay in the ledger.

  For each build, the deployment script makes a **ledger write token**.
  For a write to the lab ledger, the caller sends this token as a bearer token.
  If `LEDGER_WRITE_TOKEN` is missing or empty, `slice-runtime` gives a warning at startup.
  It sends requests to add entries without a ledger write token.
  If `ledger-svc` has a token, it rejects these requests with HTTP 401.

  The token and the password for the database role control writes.
  Each build has a different password.
  Callers can read entries without a token.
  The service `audit-svc` reads the raw entries and calculates the SHA-256 chains independently without a secret.
  The hashes cannot identify the writer.

  The consent ledger records grants for participation, contribution, mandates and disclosure.
  For each subject and type of grant, the last grant or revocation gives the state.
  The system does not use a blockchain.

- **Event backbone** uses NATS JetStream in the full design.
  Each domain has subjects, for example `orders.*`, `inventory.*`, `campaigns.*` and `cases.*`.
  The plan uses the same streams for webhook delivery and replay in `connect-svc`.
  Each receiver must accept a duplicate event without a second change to the result.

  In the POC, the broker runs on the cluster VM.
  The services send the events directly through HTTP.
  When the seller publishes an offer, `seller-svc` sends an event to the coordinator.
  When an order changes state, `seller-svc` sends an event to `connect-svc`.

  Each of these services processes one request at a time.
  To prevent a deadlock between 2 services, the sender starts a new thread.
  After a transport error or an HTTP 5xx response, the sender can send the event again.
  The limit is 5 attempts with a total wait of 15 seconds or less.

  The service `connect-svc` ignores a duplicate with the same match ID and state.
  The coordinator removes each need for which it finds a match.
  If the coordinator receives the same offer event again, it examines only the open needs.
  Thus, the duplicate event cannot cause a second match or order for the same need.
  The receivers can use JetStream without a change.

## 5. Mock boundary

Each simulation has the interface of the production component.
The caller can use the production component without a change.

| Production function | POC implementation | Contract |
|---------------------|--------------------|----------|
| Trusted execution environment (TEE) for confidential computing | For each correct request, `slice-runtime` starts a match environment and simulates attestation. | Schema for the attestation record, states in the life cycle and chain format |
| Carrier network slices | For each run, the scripts start the processes on the edge VMs and register the edges with `resource-svc`. | Allocation API, jurisdiction checks and telemetry stream |
| Identity from the SIM | `identity-mock` supplies tokens. | Token claims, actor classes and verification states |
| Payments | The service adds settlement entries. No money moves. | Calculation of shares and adjustments with entries that offset previous amounts |
| On-device matching | The match environment runs on an edge VM. | The coordinator sends the need envelope. It does not parse the envelope. The design keeps the vault on the device. |
| Tools for creative work | The asset store in `ads-svc` keeps metadata and a reference to the creative asset. | Brief, draft, approval, placement and input to the match environment |

## 6. Repository layout

The POC uses the `yuruna-project` directories for components, configuration, workloads and tests.
The Yuruna test runner uses this structure to find and run the sequences.
Bazel is the entry point for the build. Bazelisk selects the specified version.

```
amisad.dev/
  plan/                     # Design, personas, applications, scenarios and diagrams in design/
  poc/
    MODULE.bazel            # Bazel root with bzlmod and a fixed version of rules_rust
                            # Bazelisk reads .bazelversion
    build/                  # Test-AmisAdToolchain.ps1, Invoke-AmisAdBuild.ps1, New-AmisAdContainerImage.ps1,
                            # Invoke-AmisAdScenarioSuite.ps1 and Publish-ProjectArchive.ps1
    contracts/              # OpenAPI specifications for compatibility checks
    components/
      services/             # 10 Rust services from seller-svc to ledger-svc
      edge/slice-runtime/   # Rust process for matches on an edge VM in the same workspace
      apps/buyer-client/    # Rust CLI for the buyer operations in the scenarios
      apps/buyer-flutter/   # Flutter app for direct installation on Android
      apps/web-spa/         # AmisAd web app with React, TypeScript, Vite and 7 workspace routes
      lib/amisad-common/    # Shared Rust crate for configuration and health checks
      art/                  # Brand assets and color values from amisad.com
    config/localhost/       # Deployment configuration for resources, components and workloads
    workloads/services/     # One small Helm chart for each service
    db/                     # schema.sql for the ledger chains and initial data for each scenario
    test/                   # Yuruna sequences in workload.guest.*.yml for the topology and tests s001 to s010
    test/ubuntu.server.24/  # Guest scripts that the sequences download and run
    demo/                   # Browser demonstrations in the lab after a run with no errors
```

The scripts in `build/` do the tool checks and build the software and container images.
They also run the scenarios in PowerShell and publish the archive.
For each NATS subject, the plan adds the event schema with the first scenario that publishes to that subject.
The sequences include the build baseline, compilation, Kubernetes setup and deployment on the cluster VM, and preparation of the 2 edge VMs.

## 7. Scenario execution

Yuruna prepares the nodes and deploys 10 services on the cluster VM.
It finds the sequences for [scenarios.md](scenarios.md).
It runs `s001` to `s009` in the sequence `P0`, `P1`, `P2` and then runs `s010.certification`.

**Each scenario first restores the deployed snapshot of `amisad-core`.**
The restore removes the results of the previous scenario.
Each scenario uses the `/v1` APIs to prepare the data for that scenario.
Thus, the tests can also run independently.
The SQL files in `poc/db/seed/` show the data for direct SQL operations or identify the applicable API operations.

The test `s010.certification` prepares new evidence for all 4 audit dimensions.
It includes a completed match, an abort after fault injection, a consent grant and revocation, a mandate, a disclosure and an adjustment.
It then certifies these records.

Each scenario has a **Target Verification Point**.
The tests examine the totals and the chains with the APIs of `ledger-svc` and `audit-svc`.
They also read rows directly from PostgreSQL.
The attestation log gives the life cycle of each match environment.
The `/v1` APIs give the application state.
The tests examine the egress logs on the edge VMs for the specified data that must stay in the match environment.

## 8. Growth path

| POC | Full system |
|-----|-------------|
| One kubeadm node in a VM with NodePorts | A provider or the operator runs a standard Kubernetes cluster with an ingress in the cloud. Different clouds can use the same manifests without managed application services. |
| 2 edge VMs | Carrier sites with multi-access edge computing (MEC) and hardware TEEs. The hardware supplies attestation quotes with the same schema as the simulation. |
| `identity-mock` | The carrier supplies federated identity with the same token contract. |
| One PostgreSQL instance | Each service has a cluster. The ledger schemas stay the same. |
| Direct installation on Android | The stores supply Android and iOS apps from the same Flutter code. |
| Single-page app (SPA) with routes for 7 workspaces | The cluster supplies the full workspaces. A subsequent version uses a content delivery network (CDN). |
| Yuruna lab sequences | The same sequences give conformance checks in staging and production. |

## 9. Diagrams

The diagrams in [design/](design/README.md) show the parts of the design.
Each diagram has a maximum of 7 boxes.
This limit includes subgraph frames and boxes for other services.
The topology diagram has one box for each node in the lab.
The line that starts with “See” identifies the parts that use the same box or have no box.

In a flowchart, solid lines show the implementation in the POC.
Dashed lines and boxes show functions in the plan or interfaces that the POC uses through a different path.

| # | Document | Diagram type | Shows |
|---|----------|--------------|-------|
| 1 | [POC overview](design/01-overview.md) | 2 flowcharts | The 7 primary blocks and the topology of the lab |
| 2 | [AmisAd/buyer](design/02-buyer.md) | Flowchart | Buyer clients, match operation, consent, mandate controls and delegate mode |
| 3 | [AmisAd/seller](design/03-seller.md) | Flowchart | `seller-svc`, offer catalog, inventory, order states and settlement |
| 4 | [AmisAd/resource](design/04-resource.md) | Flowchart | `resource-svc`, allocation policy, placement, telemetry and incidents |
| 5 | [AmisAd/ads](design/05-ads.md) | Flowchart | `ads-svc`, campaign and studio modes, assets and attribution |
| 6 | [AmisAd/insights](design/06-insights.md) | Flowchart | `insights-svc`, threshold checks, workbench and demand outlooks |
| 7 | [AmisAd/platform](design/07-platform.md) | Flowchart | `platform-svc`, operations, support desk, registry and adjustments |
| 8 | [AmisAd/audit](design/08-audit.md) | Flowchart | `audit-svc`, chain verification, certification and reports |
| 9 | [AmisAd/connect](design/09-connect.md) | Flowchart | `connect-svc`, contracts, sandbox, credentials and webhooks |

Each sequence diagram follows the numbered steps in [scenarios.md](scenarios.md).
The POC components are participants and the personas are actors.

Each diagram has a maximum of 7 lifelines. The limit includes the actors.
The “See” line identifies participants that use the same lifeline or have no lifeline.
It also identifies steps in the plan. A dotted arrow shows a response.

| Document | Sequence for |
|----------|--------------|
| [seq.s001.fulfillment.md](design/seq.s001.fulfillment.md) | s001.fulfillment -- The gift |
| [seq.s002.fitting.md](design/seq.s002.fitting.md) | s002.fitting -- The dress |
| [seq.s003.silence.md](design/seq.s003.silence.md) | s003.silence -- The kill switch |
| [seq.s004.failover.md](design/seq.s004.failover.md) | s004.failover -- The sovereign slice |
| [seq.s005.attribution.md](design/seq.s005.attribution.md) | s005.attribution -- The campaign |
| [seq.s006.mandate.md](design/seq.s006.mandate.md) | s006.mandate -- The delegate |
| [seq.s007.inventory.md](design/seq.s007.inventory.md) | s007.inventory -- The stockroom |
| [seq.s008.mediation.md](design/seq.s008.mediation.md) | s008.mediation -- The dispute |
| [seq.s009.suppression.md](design/seq.s009.suppression.md) | s009.suppression -- The forecast |
| [seq.s010.certification.md](design/seq.s010.certification.md) | s010.certification -- The audit |

Document 1 identifies the blocks and their locations on the lab network.
Documents 2 to 9 each show one application.
An external box shows a shared service or a service that exchanges data with the application.
The 4 shared services are `fabric-coordinator`, `slice-runtime`, `identity-mock` and `ledger-svc`.
Section 4 gives their functions. Document 1 shows them as a group.

The end of each application document gives the applicable scenarios in [scenarios.md](scenarios.md).
The `seq.*` documents show the messages between the components in documents 2 to 9 in the sequence of the scenario.
The first note gives the initial conditions.
The last note gives the Target Verification Point that Yuruna examines.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
