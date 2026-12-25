# AmisAd POC

Service behavior, retry rules, HTTP limits, and localized errors are documented in
[service contracts](contracts/service-behavior.md).

Code skeletons for the AmisAd proof of concept, laid out in the
**yuruna-project convention** so the Yuruna test runner discovers and drives them.
Design: [../plan/design.md](../plan/design.md) - scenarios:
[../plan/scenarios.md](../plan/scenarios.md).

Repository and deployment software declarations are recorded in the
[SBOM](../docs/sbom/README.md).

## Layout

| Path | Contents |
|------|----------|
| `MODULE.bazel`, `.bazelversion`, `BUILD.bazel` | Bazel root (bzlmod, pinned via bazelisk) |
| `build/` | `Test-AmisAdToolchain.ps1` (toolchain check), `Invoke-AmisAdBuild.ps1`, `New-AmisAdContainerImage.ps1`, `Invoke-AmisAdScenarioSuite.ps1` (the PowerShell scenario runner), `Publish-ProjectArchive.ps1` (project archive publisher for HEAD) |
| `contracts/` | OpenAPI specs per service -- real `/v1` routes for the implemented scenarios, plus `/health`/`/version` -- + event-schema placeholders |
| `components/services/` | 10 Rust services (seller, resource, ads, insights, platform, audit, connect, fabric-coordinator, identity-mock, ledger) |
| `components/edge/slice-runtime/` | Rust executable for match environments on an edge VM |
| `components/apps/buyer-client/` | Buyer CLI in Rust -- drives the s001-s010 buyer, delegate, campaign, and disclosure paths |
| `components/apps/buyer-flutter/` | Android buyer app (Flutter, side-loaded) |
| `components/apps/web-spa/` | AmisAd web app (React, TypeScript, Vite), 7 workspace routes |
| `components/lib/amisad-common/` | AmisAd shared crate for configuration and health checks |
| `components/art/` | Brand assets from amisad.com + palette tokens (canonical) |
| `config/localhost/` | Three-phase deploy skeletons (resources -> components -> workloads) |
| `workloads/services/` | Minimal Helm chart per service (liveness probe on `/health`) |
| `db/` | `schema.sql` (schemas + hash-chained ledger tables) + per-scenario seed skeletons |
| `test/workload.guest.*.yml` | Active Yuruna sequences: the topology chains (amisad-build, -core k8s/deploy, -edge-a/b) + s001.fulfillment ... s010.certification |
| `test/ubuntu.server.24/` | Guest scripts the sequences fetch-and-execute |
| `demo/` | Two browser-driven 30-minute demos (`by-act`, `data-view`) on the topology a green run leaves live |
| `demo.md` / `test.md` / `usernames.md` | Running the demo by hand - test automation - guest username map |

## Building

```
build/Test-AmisAdToolchain.ps1       # verify toolchains (bazelisk, cargo, node/npm, flutter REQUIRED)
build/Invoke-AmisAdBuild.ps1         # toolchain check -> bazel build //... -> app wrappers
build/New-AmisAdContainerImage.ps1   # docker images (optional; Docker required)
```

`bazel build //...` builds the entire Rust workspace via rules_rust. Cargo
works directly too (`cargo build --workspace`) -- the two share the same
sources. Cargo container builds use `--locked`. The toolchain check rejects failed native
version probes, requires Bazel 9.3.0 and Rust/Cargo 1.99.0 or newer, and accepts
Node 20.19+ on 20.x or Node 22.12+ on newer supported lines.

## Deliberate skeleton choices

- **One third-party crate: `postgres`.** The services serve their routes with
  the std-only responder in `amisad-common`; the first external dependency is
  the PostgreSQL client for the durable ledger, catalog and policy stores,
  wired through **crate_universe** in `MODULE.bazel` with the committed
  `Cargo.lock`. (Actix replaces the responder when the surface outgrows it --
  plan/design.md section 1.)
- **App builds are `bazel run` wrappers.** Flutter and Vite have no mature
  Bazel rules, and their toolchains fight sandboxing (Gradle/pub/npm caches).
  `sh_binary` wrappers keep Bazel as the single entry point without lying
  about hermeticity; `Invoke-AmisAdBuild.ps1` runs all three stages. Under `bazel run`,
  each wrapper resolves its app from `BUILD_WORKSPACE_DIRECTORY`, so manifests,
  source files, and outputs are read/written in the actual checkout. A direct
  invocation resolves the directory containing the script.
- **Flutter platform scaffolding is hydrated, not committed.** `build.sh`
  runs `flutter create --platforms=android .` on first build; only
  `pubspec.yaml`, `lib/`, and `assets/` are source of truth.
- **All ten scenarios (s001-s010) are implemented and asserted end to end**
  against the design topology. Each restores the `amisad-core` snapshot as its
  state reset and drives each target verification point over SSH
  ([test.md](test.md)).

## Running it

- **Test automation** (clean machine -> build the design topology -> every
  implemented scenario against `amisad-core`): [test.md](test.md).
- **Demo by hand** (prebuild once, then drive the deployed topology manually,
  including the mobile app): [demo.md](demo.md). For the browser-driven
  30-minute walkthroughs, see [demo/README.md](demo/README.md).
- **Hostnames + usernames** (per-VM `<hostname>-admin` + the eleven
  demo personas, and why): [usernames.md](usernames.md).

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

- **PostgreSQL for the ledgers, the seller and the allocation policies;
  in-memory for the rest.** ledger-svc, seller-svc and resource-svc write
  through to PostgreSQL on the cluster VM (`DATABASE_URL` from the helm values;
  `db/schema.sql`) and reload on start -- chains, orders, offers, and
  allocation policies survive pod restarts, and the application database role has no
  UPDATE/DELETE on the three append-only ledger tables, so append-only is database-enforced.
  Without `DATABASE_URL` the same binaries run in-memory (that is how
  `cargo test` stays hermetic). resource-svc's edge registry, telemetry and
  incidents, and identity-mock's tokens, stay in process behind the real APIs.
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
- **Direct HTTP events, not NATS yet.** Order status flows by polling;
  s003.silence's offer-published event is a direct HTTP notify from
  seller-svc to the coordinator, sent from a detached thread so the two
  services, each running one handler at a time, cannot deadlock. A transport
  error or a 5xx is resent after 1, 2, 4 and 8 seconds (five attempts in all).
  A repeated event cannot match or order a need twice, because the
  coordinator's matching cycle removes each need it matches, but it does
  dispatch the needs still open again, each in a new attested environment, so
  a resend can append attestation rows. The JetStream wiring stays a later
  step.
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

s003.silence makes consent the third hash-chained ledger and the fabric's
execution-time gate. A need with no fitting offer now stays **open** on the
coordinator; publishing an offer fires an offer-published event that re-runs
matching over the open needs -- and the consent check inside that cycle is
what makes revocation *silent*: **Pause** (`buyer-client pause`) appends only a participation
revocation (keyed by a buyer pseudonym, never a name), after which
a perfectly fitting new offer produces no environment, no match, and no
notification, while the pre-revocation order still settles normally.
**Withdraw** (`withdraw`) ends aggregate contribution (insights-svc's minimal aggregation
cycle counts only consent-contributing open needs -- counts, never content);
**Resume** (`resume`) grants both participation and contribution. The coordinator immediately retries open needs.
The target verification point asserts zero growth in the attestation log across the paused window, the
full grant -> revoke -> re-grant history on the verifying consent chain, and
its rows in PostgreSQL.

The coordinator keeps open requests in memory.
After a restart, the coordinator no longer has these requests.
The consent ledger keeps the consent history in PostgreSQL.
The buyer pseudonym is a hash of the actor and class without a salt.
All callers can read the consent history for that pseudonym.

Before a new booking, the coordinator examines the participation consent for the subject of the shortlist.
If the buyer revoked this consent, the coordinator rejects the new booking with HTTP 403.
For a completed booking, a request with the same handle, offer and slot gives the previous result.

## s004.failover implementation notes

s004.failover proves the fabric fails *safe*. Both edges now run
`slice-runtime` with an attested **region identity**; resource-svc's default
placement is capacity-greedy across regions, and Tom's allocation policy is
what pins the restricted jurisdiction to its compliant region -- the roomier
region-b is excluded at allocation time (both facts positively asserted). The
harness arms two consecutive **isolation faults**: each armed environment
self-terminates BEFORE the envelope is opened (created -> attested -> aborted
-> destroyed, fault reason attested, no match record, nothing need-derived in
the abort trail), the abort telemetry raises incidents in Tom's incident queue, and
the coordinator's automatic retry (three attempts, same compliant placement)
completes the match with exactly one settlement -- hosting revenue for the
completed environment only. Tom escalates the systemic pattern to Priya:
platform-svc's first real surface, an operations case linking both
aborted lifecycles by environment ID only.

## s005.attribution implementation notes

s005.attribution turns ads-svc real and proves attribution survives without
tracking. Marcel creates a campaign and a creative brief; Kai produces an
approved asset; Marcel activates it. The coordinator fetches active campaigns
for the region and passes them INTO the match environment, where slice-runtime
boosts a qualifying offer with the creative (logged in the environment
ingress log) - the creative is rendered inside the environment, never outside.
On **Accept**, the booking settles a five-way split: seller/network/platform from the
offer price as before, plus ad partner credit for the agency and creator funded by the campaign's
cost per boosted match in addition to the price (seller revenue unchanged). ads-svc
records the attribution, decrements the budget by the commitment (not
impressions), and serves aggregate-only agency/creator dashboards. The target verification point
asserts non-zero agency+creator credit referencing campaign+asset ids,
dashboard/ledger consistency, the creative in ingress, and zero buyer signal
on the campaign side.

## s006.mandate implementation notes

s006.mandate adds delegated authority. Maya grants Pat a mandate
(category, per-item limit, expiry) recorded on the consent ledger as a third
grant type ('mandate') and held in the coordinator for scope. In delegate mode, Pat sees Maya as principal. Every delegated need is dispatched with a
manual policy, so the environment returns a shortlist whatever the sealed
envelope says and the coordinator decides commit or hold against the per-item limit; an
approval whose commit fails stays held for Maya's retry, and one given after
the mandate expired, or was re-granted for another category, is refused (403
`mandate_not_valid`). An in-scope need within the per-item limit closes on Pat's authority
with dual attribution (actor Pat, principal Maya, mandate ref) on Maya's
activity trail, and a commit that fails part-way stays pending, so Pat's retry
of the same need resumes it with the same match (unless the seller refused the
order outright or the mandate was revoked, which leave nothing pending); an
above-limit match is **pending approval** (`held-for-approval`). Closing occurs only
after Maya's recorded approval; an out-of-scope category is refused at
submission (scope is fabric-enforceable, so it is checked before any
environment - zero environments, zero ledger entries); and revocation clears
the workspace in delegate mode and fails every subsequent delegated attempt
immediately. **Accept** also works without booking a fitting slot.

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

s008.mediation proves support cannot become surveillance. A support case opens
in platform-svc carrying operational METADATA only (order state, settlement) -
no buyer identity ever reaches it. When metadata is not enough, Sam requests a
scoped, time-boxed disclosure; Maya grants it through the coordinator, which
records a `disclosure` grant on the consent ledger under her PSEUDONYMOUS
subject and delivers the artifact to the case with an expiry. Sam refunds
through platform-svc (`POST /v1/support/cases/refund` with the case id), which
takes the match from the case and posts compensating settlement entries
(negatives) referencing the case to ledger-svc with the ledger write token -
history is never edited, so the chains still verify and the derived net
reflects the refund. After the grant expires the artifact access path is gone (410). The
consent ledger gains its fourth grant type (`disclosure`), and the settlement
ledger its `adjust` endpoint.

## s009.suppression implementation notes

s009.suppression is the analytics window, and its central assertion is a
SUPPRESSION. insights-svc records demand/supply per (category, region); any
aggregate below the anonymity threshold is omitted entirely - absent from
Dana's demand workbench, from every published demand outlook, and from the
unmet-demand flags (never zeroed, indistinguishable from no data). Dana
publishes an immutable demand outlook; Elena's seller demand-outlook view
and Marcel's ads demand view are thin reads of that same version, so their
figures are identical by construction. The harness proves the below-threshold
region appears in no view anywhere downstream.

## s010.certification implementation notes

s010.certification is the capstone. audit-svc examines the evidence trail again
independently in four dimensions:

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

audit-svc does not use the reports of the ledger about its data (it recomputes the SHA-256 chains
from the raw dumps). Because each scenario restores a fresh snapshot, s010 self-seeds a
representative corpus (a completed match + an injected abort, consent
grant/revoke, a mandate, a disclosure + adjustment, each match and delivery
leaving its consent "use" entry) and certifies THAT. It
localizes a deliberate tamper to the exact modified record, delivers findings
to Priya in the platform, and its own access log proves it only ever read -
no writes, no personal-data scope.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026 by Alisson Sol et al.
