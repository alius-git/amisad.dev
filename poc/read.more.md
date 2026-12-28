# AmisAd build and test details

[Build and test instructions](README.md)

## Layout

The folders follow the structure of a Yuruna project.
The test runner reads the project sequences in `test/`.

| Path | Contents |
| --- | --- |
| `MODULE.bazel`, `.bazelversion`, `BUILD.bazel` | Bazel modules, version for Bazelisk and build targets |
| `build/` | Tool checks, builds, image generation, tests and the archive for HEAD |
| `contracts/` | OpenAPI routes under `/v1`, `/health` and `/version`, and the [event contracts](contracts/events/README.md) |
| `components/services/` | 10 Rust services for the seller, resources, advertising, insights, platform, audit, integration, coordination, identity and ledgers |
| `components/edge/slice-runtime/` | Match environments on an edge VM |
| `components/apps/buyer-client/` | Rust client for the buyer and the delegate in scenarios `s001` to `s010` |
| `components/apps/buyer-flutter/` | [Android application](components/apps/buyer-flutter/README.md) |
| `components/apps/web-spa/` | React application with TypeScript, Vite and 7 routes |
| `components/lib/amisad-common/` | Shared Rust code for configuration and health checks |
| `components/art/` | [Icons and colors](components/art/README.md) from `amisad.com` |
| `config/localhost/` | Resources, components and workloads for deployment, in that sequence |
| `workloads/services/` | Helm chart for each service with a probe for `/health` |
| `db/` | `schema.sql`, ledgers with hash chains and initial data for the scenarios |
| `test/workload.guest.*.yml` | Sequences for the build, cluster, 2 edge VMs and 10 scenarios |
| `test/ubuntu.server.24/` | Scripts that the guest downloads and runs |
| `demo/` | 2 browser demonstrations of 30 minutes each |

## Build options

`Invoke-AmisAdBuild.ps1` first runs `Test-AmisAdToolchain.ps1`.
If a version command fails, the tool check fails.
The script runs `bazel build //...` for Rust with `rules_rust`.
Then it uses `bazel run` for the web and Android applications.
For Rust only, you can also use `cargo build --workspace` with the same source files.
Cargo uses `--locked` in the container builds.

The HTTP responder in `amisad-common` uses the Rust standard library.
The design specifies Actix for a larger set of routes.
The services use the `postgres` crate for the ledgers, catalog and policies.
`crate_universe` in `MODULE.bazel` uses the versions in `Cargo.lock`.

The Gradle, pub and npm caches need access outside the Bazel sandbox.
Each `sh_binary` wrapper finds its application in `BUILD_WORKSPACE_DIRECTORY`.
It reads the manifests and writes the outputs in the checkout.
If you run a wrapper directly, it uses the folder that contains the script.

On the first Android build, `build.sh` runs `flutter create --platforms=android --project-name amisad_buyer .`.
The repository contains `pubspec.yaml`, `lib/` and `assets/`.
Git ignores the Android files that Flutter creates.

## Running it

See [test.md](test.md) for `build/Invoke-AmisAdScenarioSuite.ps1` and [the archive publisher](test.md#project-archive-helper).
For each scenario, the test restores the `amisad-core` snapshot.
Then it examines the results through SSH.

The [lab topology](../plan/design/01-overview.md) includes 4 AmisAd VMs.
The build VM (`amisad-build`) compiles the workspace.
It sends the binary archive for the target architecture to the stash service (`yuruna-stash-service`).
The service keeps a record of each upload.

The cluster VM (`amisad-core`) downloads the archive and deploys 10 services.
Each service runs in a software container with the files for that service.
The cluster VM builds each container image from a distroless base image.

The 2 edge VMs are `amisad-edge-a` and `amisad-edge-b`.
If a test uses an edge VM, the script copies `slice-runtime` to the VM with SSH.
The script registers an edge in `resource-svc`.
An edge is an endpoint with a region and a capacity.

## s001.fulfillment implementation notes

In `s001.fulfillment`, the buyer CLI (`buyer-client`) sends a request for a gift from Maya in a need envelope.
The coordinator examines the token and gets a placement for the jurisdiction.
It sends the envelope and the offers to the edge.
The match environment selects an offer and sends the settlement instruction.
When the seller sets the order state to `fulfilled`, the service records the settlement for 4 parties.
At the end, the test examines each result on the [lab topology](#running-it).

The prototype and the design are different in these areas.
The differences do not change the API contracts in `contracts/openapi/`.

- **Database storage.** The services `ledger-svc`, `seller-svc` and `resource-svc` write to PostgreSQL on the cluster VM.
  The Helm charts supply `DATABASE_URL`.
  On startup, the services read the chains, orders, offers and allocation policies again.
  The role for the application cannot use UPDATE or DELETE on the 3 append-only ledgers.
  See `db/schema.sql`.

  Without `DATABASE_URL`, the services keep the data in memory.
  Thus, `cargo test` can run without a database.
  The edge registry, telemetry and incidents in `resource-svc` always stay in memory.
  The same applies to the tokens in `identity-mock`.
- **Ledger write token.** The deployment script makes a token for each build.
  It keeps the token in the Kubernetes Secret `amisad/amisad-ledger-write`.
  The charts for `ledger-svc`, `fabric-coordinator`, `seller-svc` and `platform-svc` use `ledger_write_secret` to read this Secret.
  The test script sends the token to `slice-runtime` on standard input through SSH.

  If `ledger-svc` has a token, each POST must include `Authorization: Bearer <LEDGER_WRITE_TOKEN>` with that token.
  Without the correct token, the service gives HTTP 401 with `write_token_required`.
  If `ledger-svc` has no token, it accepts writes from all callers and gives a warning on `stderr`.
  If `slice-runtime` has no token, it gives a warning at startup and sends requests without a ledger write token.
  The token does not identify the caller.
  Reads do not use a token.

  The hash chains use SHA-256.
  The audit service can do a check of these chains without a secret.

- **Support cases.** To open a case, request disclosure, give a refund or close a case, the caller supplies a token for Sam.
  The token goes in the request body.
  The service `platform-svc` sends it to `identity-mock` for a check.
  For an incorrect token, the result is HTTP 401 with `unverified_actor`.
  For a different actor, the result is HTTP 403 with `support_agent_required`.
  The service does not limit access to read a case.

  The token identifies the actor `sam`.
  The prototype does not authenticate the person.
  On NodePort `30084`, `POST /v1/tokens` in `identity-mock` accepts all actor names without credentials.
  Thus, a caller with access to the node can get a token for Sam.
  The caller can open a case for each match and give one refund.

  For a disclosure grant from the buyer, the coordinator supplies the ledger write token.
  If `platform-svc` has no token, it accepts a grant without a token.
  If it has a token, an incorrect or missing token gives HTTP 401 with `grant_token_required`.

- **Need envelope.** The coordinator sends the JSON string. It does not parse the string.
  The prototype does not encrypt this string.
  The match environment reads the request and budget.
  The order and the egress log include the context that the buyer supplies.
- **HTTP events.** The services poll for the order status.
  In `s003.silence`, a separate thread in `seller-svc` sends the offer event to the coordinator through HTTP.
  Each service has one handler.
  A separate thread prevents a deadlock when the coordinator reads the catalog.
  The design specifies NATS JetStream for a later version.

  After a transport error or HTTP 5xx, the thread tries again after 1, 2, 4 and 8 seconds.
  The maximum is 5 attempts.
  The coordinator removes each request that has a match.
  A repeated event cannot cause a second match or order for that request.
  Each open request gets a new match environment, which can add attestation records.
- **Match environment.** For each correct request to `POST /v1/environments`, `slice-runtime` creates a match environment.
  The attestation log gives the sequence `created`, `attested`, `executed` or `aborted`, then `destroyed`.
  Before the response, `slice-runtime` destroys the match environment.
  The process stays available for the next request.
- **Edge VM.** By default, `slice-runtime` runs on `amisad-edge-a`.
  The script gets the address from the host name or the address file on the host service.
  If the address is unknown, the scenario stops unless `AMISAD_ALLOW_SINGLE_VM=1` lets the script use the cluster VM.
  If the address is known but the script cannot connect to it, the scenario stops with an error.

## s002.fitting implementation notes

In `s002.fitting`, the match environment examines the necessary attributes, exclusions and available appointments.
For manual approval, it gives a shortlist without a match ID or settlement instruction.
The booking (`buyer-client book`) makes the commitment.

The coordinator sends a settlement instruction and makes an order.
The calculation in `amisad-common` is the same as for automatic closing.
The appointment gives the slot ID and day without the name of the buyer.
For this handle, the log gives 2 notifications, `shortlist` and `booking-confirmed`.
When Elena sets the order state to `fulfilled`, the service records the settlement as in `s001`.

## s003.silence implementation notes

The consent ledger is the third ledger with a hash chain.
The coordinator keeps a request open if no offer meets its conditions.
A new offer starts a search for matches.
Before each match, the coordinator examines the consent for participation.

**Pause** (`buyer-client pause`) revokes participation for the buyer pseudonym.
The ledger does not include the name of the buyer.
During the pause, a new offer causes no match environment, match or notification.
A previous order can still reach settlement.

**Withdraw** (`withdraw`) stops contributions to the totals in `insights-svc`.
The service counts only open requests with consent.
It does not include their contents.
**Resume** (`resume`) gives both permissions again.
The coordinator tries the open requests again immediately.

The test examines the history of both grants, their revocation and the new grants in the chain and PostgreSQL.
It also makes sure that the attestation log has no new entries during the pause.

The coordinator keeps open requests in memory.
After a restart, the coordinator no longer has these requests.
The consent ledger keeps the consent history in PostgreSQL.
The buyer pseudonym is a hash of the actor and class without a salt.
All callers can read the consent history for that pseudonym.

Before a new booking, the coordinator examines the participation consent for the subject of the shortlist.
If the buyer revoked this consent, the coordinator rejects the new booking with HTTP 403.
For a completed booking, a request with the same handle, offer and slot gives the previous result.

## s004.failover implementation notes

Both edges run `slice-runtime` with an attestation of their region.
By default, `resource-svc` selects the region with the most capacity.
Tom sets a policy for the restricted jurisdiction.
The test makes sure that the policy excludes `region-b` despite its larger capacity.

The test causes 2 successive isolation faults.
Each environment stops before it opens the envelope.
The attestation gives the cause and the states `created`, `attested`, `aborted` and `destroyed`.
The log has no match record or data from the request.
Tom gets an incident for each failure.

The coordinator makes 3 attempts in the permitted region.
Only the last environment completes the match and gets a payment for hosting.
There is one settlement.
Tom sends Priya a case in `platform-svc` with the 2 environment IDs.

## s005.attribution implementation notes

Marcel creates a campaign and a brief in `ads-svc`.
Kai makes an asset for approval.
Marcel activates the campaign with the approved asset.
The coordinator sends active campaigns for the region to the match environment.
Only that environment shows the asset for an applicable offer.
The ingress log includes the asset.

When the buyer selects **Accept**, the seller, network and platform get their shares of the offer price.
The campaign pays the agency and creator separately for the match.
The seller gets the same amount.
The service records the credit and subtracts the cost from the budget at commitment.
The number of views does not change the cost.

The test compares the totals for the agency and creator with the ledger.
Both credits must be positive and refer to the campaign and asset.
The test also examines the ingress log and makes sure that the campaign gets no buyer data.

## s006.mandate implementation notes

Maya gives Pat a mandate with a category, a price limit for each item and an expiration time.
The consent ledger records the `mandate` grant.
The coordinator keeps its limits.
Pat sees Maya as the principal in delegate mode.

The coordinator requests a shortlist for each applicable request from Pat.
It uses manual approval even if the envelope specifies automatic closing.
Within the price limit, Pat can complete the match.
The record for Maya includes Pat, Maya and the mandate reference.
**Accept** can complete a match without a fitting appointment.

Above the limit, the state is `held-for-approval` until Maya approves the match.
If the mandate expires or changes to a different category, approval gives HTTP 403 (`mandate_not_valid`).
If the commitment fails, Maya can try the approval again.
Pat can also send the same request again to continue a pending match.
A refusal from the seller or a revocation of the mandate removes that pending match.

The coordinator rejects a category outside the mandate before it creates an environment or writes to a ledger.
Revocation clears the workspace for the delegate and prevents further requests.

## s007.inventory implementation notes

In `s007.inventory`, Alex registers as a partner in the sandbox and certifies a connector.
Elena grants access to the offer catalog, inventory and orders for one tenant.
The connector sends the offer catalog from the ERP system to `connect-svc`.
After a sale, it sends a stock of 0 for the lamp.
The price of the lamp is less than the price of the clock. Only the clock is available for a match.

The `delta_ts` field gives the inventory source version for an offer.
The test uses the time in seconds for this value.
The seller service accepts the same version again only if the stock is the same.
It rejects a previous version or a different stock for the same version.

A different thread in `seller-svc` sends each order event to `connect-svc`.
After a transmission error, the thread sends the event again as for a new offer.
For the ERP system, `connect-svc` keeps the order state.
It ignores a duplicate event with the same match ID and state.
The gateway does not set an order to a previous state.

If the grant does not include a request, the gateway records and rejects the request without data.
After Elena revokes the grant, the connector cannot use the credential.
The offer catalog stays available to Elena.
The test examines the audit and inventory responses for specified words and fields from the buyer request.

## s008.mediation implementation notes

The case in `platform-svc` has order and settlement metadata without the identity of the buyer.
If Sam needs more data, Sam requests a disclosure for the case.
Maya gives permission through the coordinator.
The coordinator records a `disclosure` grant with her pseudonym on the consent ledger.
It sends the data and the expiration time to the case.
After expiration, a request for the data gives HTTP 410.

Sam sends the case ID to `POST /v1/support/cases/refund`.
The service gets the match from the case.
It uses the ledger write token to send negative entries with the case reference to the `adjust` endpoint.
The entries change the net amount and keep the previous records and chains intact.

## s009.suppression implementation notes

`insights-svc` records demand and supply for each category and region.
It omits totals below the anonymity limit.
The workbench, published outlooks and indications of unmet demand have no entry for that region.
The test makes sure that the region does not appear in any of these views.

Dana publishes an outlook that cannot change.
Elena and Marcel read the same version through the seller and advertising services.
Thus, both see the same values.

## s010.certification implementation notes

The audit service `audit-svc` calculates the SHA-256 chains again from the source records.
It does 4 independent checks.

- **Attestation continuity**: each environment has the lifecycle
  created -> attested -> executed|aborted -> destroyed.
- **Residency**: the region agrees with the jurisdiction.
- **Consent**: the chain is intact. A replay of the chain shows that each match had an
  applicable consent when it executed. This consent is a participation that is not
  revoked, or an active mandate for the category. With a mandate, the price is within the
  per-item limit, or the principal approved the match. Each disclosure is inside its case
  and window.
- **Settlement evidence**: each party and amount agrees with its instruction. The payments
  and refunds are complete, and the cases do not conflict.

Each scenario starts with a new copy of the snapshot.
Thus, `s010` supplies its own records.
They include a complete match, an abort, a grant, a revocation, a mandate, a disclosure and an adjustment.
Each match and delivery has a consent record for its use.

The test changes one record.
The auditor identifies that record and sends the results to Priya through the platform.
The access log shows only read operations without access to personal data.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
