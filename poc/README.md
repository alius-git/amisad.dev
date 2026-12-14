# AmisAd POC

Service behavior, retry rules, HTTP limits, and localized errors are documented in
[service contracts](contracts/service-behavior.md).

Code skeletons for the AmisAd proof of concept, laid out in the
**yuruna-project convention** so the Yuruna test runner discovers and drives them.
Design: [../plan/design.md](../plan/design.md) - scenarios:
[../plan/scenarios.md](../plan/scenarios.md).

Repository and deployment software declarations are recorded in the
[software bill of materials](../docs/sbom/README.md).

## Layout

| Path | Contents |
|------|----------|
| `MODULE.bazel`, `.bazelversion`, `BUILD.bazel` | Bazel root (bzlmod, pinned via bazelisk) |
| `build/` | `Test-AmisAdToolchain.ps1` (toolchain check), `Invoke-AmisAdBuild.ps1`, `New-AmisAdContainerImage.ps1`, `Invoke-AmisAdScenarioSuite.ps1` (the PowerShell scenario runner), `Publish-ProjectArchive.ps1` (project archive publisher for HEAD) |
| `contracts/` | OpenAPI specs per service -- real `/v1` routes for the implemented scenarios, plus `/health`/`/version` -- + event-schema placeholders |
| `components/services/` | 10 Rust services (seller, resource, ads, insights, platform, audit, connect, fabric-coordinator, identity-mock, ledger) |
| `components/edge/slice-runtime/` | Stateless edge runtime (Rust) |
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

The lab builds the design topology
([plan/design/01-overview.md](../plan/design/01-overview.md)):
`amisad-build` compiles the workspace and uploads the architecture-specific binary archive to
the stash service (`yuruna-stash-service`, durable per-upload record);
`amisad-core` downloads it, builds thin distroless images, and deploys the
ten services; `amisad-edge-a`/`-b` are the stateless region edge VMs
(`slice-runtime` delivered per scenario run over SSH).

## s001.fulfillment implementation notes

s001.fulfillment is the base path: `buyer-client` (the buyer CLI)
submits Maya's gift need as an opaque envelope; the coordinator verifies the
token, gets a jurisdiction-checked placement, and dispatches envelope + offers
to `slice-runtime`; the environment matches, attests its full lifecycle,
emits the settlement instruction, and destroys itself; seller fulfillment
confirms the four-way split on the hash-chained ledger. It spans the full
topology (see "Running it" above), asserting each target verification
point at the end.

Deviations from the target design, deliberate and to be retired in later
scenarios -- the wire contracts (`contracts/openapi/`) are unchanged by all of
them:

- **PostgreSQL for the ledgers, the seller and the jurisdiction policies;
  in-memory for the rest.** ledger-svc, seller-svc and resource-svc write
  through to PostgreSQL on the cluster VM (`DATABASE_URL` from the helm values;
  `db/schema.sql`) and reload on start -- chains, orders, offers, and
  jurisdiction policies survive pod restarts, and the application database role has no
  UPDATE/DELETE on ledger tables, so append-only is database-enforced.
  Without `DATABASE_URL` the same binaries run in-memory (that is how
  `cargo test` stays hermetic). resource-svc's edge registry, telemetry and
  incidents, and identity-mock's tokens, stay in process behind the real APIs.
- **One per-build write token on the ledger, not per-caller identity.**
  ledger-svc refuses any POST without `Authorization: Bearer <LEDGER_WRITE_TOKEN>`
  (401 `write_token_required`); reads stay open. The deploy step makes the
  token for each build and keeps it only in Secret `amisad/amisad-ledger-write`,
  which the ledger-svc, fabric-coordinator, seller-svc and platform-svc charts
  read (`ledgerWriteSecret`); the scenario start hands it to the edges'
  slice-runtime on SSH standard input. The chains stay plain SHA-256, so
  audit-svc verifies them with no secret. The token admits the writer set, not
  an individual caller. Without it (`cargo test`, hand runs) appends are open
  and ledger-svc says so on stderr. Refunds go through platform-svc, whose
  support case writes (open a case, request a disclosure, refund, resolve)
  need Sam's identity-mock token in the body: platform-svc verifies it with
  identity-mock, as the coordinator does for buyers, and answers 401
  `unverified_actor` for a token identity does not accept and 403
  `support_agent_required` for another actor. That check binds a write to
  the actor `sam`, not to an authenticated person: identity-mock, the one
  mock identity every persona uses, issues a token for whatever actor
  `POST /v1/tokens` names, with no credential, on NodePort `30084`, so anyone
  who can reach the node can still mint Sam's token, open a case for any
  match and refund it once. Case reads stay open. The coordinator's delivery of a buyer's
  disclosure grant carries the write token instead, which platform-svc then
  requires (401 `grant_token_required`); without one it stays open, like the
  ledger.
- **Envelope opacity instead of encryption.** Upstream services carry the
  envelope as an opaque string and never parse it (checkable in code and by
  the egress assert); actual envelope crypto is TODO.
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
- **Ephemeral match environments.** `slice-runtime` is a persistent edge
  process; each request runs one attested created->attested->executed->destroyed
  environment whose state drops at response time.
- **Real edge required by default.** slice-runtime runs on `amisad-edge-a`
  (resolved from its hostname or host service IP address file). An unresolved edge
  stops the scenario unless `AMISAD_ALLOW_SINGLE_VM=1` explicitly permits
  running it on the cluster VM. A resolved but unreachable edge still fails.

## s002.fitting implementation notes

s002.fitting adds manual approval on the same services: the match
environment evaluates the extended constraints (required attributes,
exclusions, fitting availability) and, for a manual need, returns a
**shortlist** and commits nothing -- no match ID, no settlement instruction.
The buyer's explicit booking (`buyer-client book`) is the commitment: the
coordinator posts the settlement instruction (splits shared with the sealed
auto path via `amisad-common`), creates the seller order with an
**identity-free appointment** (slot id + day), and delivers the second of
exactly two notifications (`shortlist`, `booking-confirmed`) on its per-handle
log -- the buyer's only surface. Elena advancing the order to fulfilled settles
the split as in s001.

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

s003-specific deviations, deliberate: the coordinator's open needs are
in-memory (a pod restart drops them while the consent chain persists);
bookings still ride the handle as bearer and are not consent-gated (the
booking step's consent check is future work); and the buyer pseudonym is an
unsalted hash of the verified actor with a world-readable per-subject consent
history -- pseudonymous, not anonymous.

## s004.failover implementation notes

s004.failover proves the fabric fails *safe*. Both edges now run
`slice-runtime` with an attested **region identity**; resource-svc's default
placement is capacity-greedy across regions, and Tom's jurisdiction policy is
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

s007.inventory turns connect-svc real and makes external truth govern
matching. Alex registers as a partner (sandbox only) and certifies a
connector; Elena grants scoped credentials (catalog, inventory, orders) capped
to exactly that scope. The connector syncs the ERP catalog into Elena's tenant
and an inventory delta that zeroes the last unit of an item - a zeroed offer
leaves the matchable catalog (seller-svc per-offer stock), so a buyer need
matches only the in-stock alternative even though the zeroed item was cheaper.
Order-lifecycle events mirror to the ERP idempotently (a replayed delivery is
a no-op); an out-of-scope call is refused on credential scope and logged with
nothing returned; and revocation kills the credentials while Elena's catalog
stays intact. No buyer identity or need content crosses the integration
surface. The seller->connect order webhook is sent from a detached thread and
resent like the offer-published event; connect-svc drops a repeated
(match id, state) delivery and never rolls back its ERP order replica, so a resend
leaves the replica unchanged.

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

s010.certification is the capstone: audit-svc independently re-verifies the
evidence trail across FOUR dimensions - attestation continuity (every
environment's created -> attested -> executed|aborted -> destroyed lifecycle),
residency (region satisfies jurisdiction), consent (the chain is intact, and
replaying it shows every match was backed by a consent that held when it
executed: participation not revoked, or an active in-scope mandate within its
cap or approved, and every disclosure delivered inside its case and window),
and settlement evidence (every party and amount matches
its instruction, payments and refunds are complete, and cases do not conflict)
-- trusting no self-report from the ledger (it recomputes the SHA-256 chains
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
