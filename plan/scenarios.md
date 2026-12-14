# AmisAd Verification Scenarios

**Companion documents:** [personas.md](personas.md) -- the actors in these sequences - [applications.md](applications.md) -- the applications and shared foundations they traverse - [design.md](design.md) -- the POC design that implements them, with one sequence diagram per scenario under [design/](design/).

This document is the functional blueprint for the end-to-end automated system demo, executed on the **Yuruna** verification framework. Yuruna asserts that resources are configured to verify components against anticipated workloads; each scenario below is one discoverable test **sequence**, written in structured natural language -- the narrative contract a Yuruna sequence implements, not the script itself.

**Conventions**

- **Actors** are the personas defined in [personas.md](personas.md); **applications** and **shared foundations** are as defined in [applications.md](applications.md).
- **Execution environment.** Sequences may span web, local, or mobile application interfaces -- whatever surface each application presents. Scenarios describe the end-to-end user and system journey only; current temporary guest-environment limitations within the Yuruna framework are out of scope for this design.
- **Priorities.** `P0` -- the core value loop and the privacy promise; nothing else matters if these fail. `P1` -- the trust-boundary and economic expansions that make the ecosystem viable at scale. `P2` -- governance and insight capstones that consume the evidence the rest produce. Scenarios are ordered by rank; within a rank, by dependency.
- **Target verification point.** The desired state (and, where applicable, cryptographic proof) Yuruna must assert to declare the sequence successful. Every assertion names observable state -- ledger entries, application views, attestation records -- never internal implementation detail.

---

<a id="s001fulfillment-intent-driven-edge-match-and-automated-fulfillment"></a>

## s001.fulfillment: The gift

**Objective & Priority.** Validate the golden path -- the complete value loop of a private need auto-closing against a standing offer, fulfilled and settled across all four parties. **Priority: P0, ranked first** -- this is the product: if a need cannot privately become a delivered, settled order, no other scenario has meaning.

**Cross-Refs:** *Personas:* Maya, Elena, Tom - *Applications:* AmisAd/buyer, AmisAd/seller, AmisAd/resource - *Foundations:* Matching Fabric, Identity & Verification, Consent Ledger, Settlement Ledger - *Sequence diagram:* [seq.s001.fulfillment](design/seq.s001.fulfillment.md)

**Step-by-Step Sequence**

1. Maya (verified subscriber, active participation consent) states a need in AmisAd/buyer: a wish-list gift, buyer budget, delivery city, delivery deadline -- and sets the closing policy to automatic.
2. Elena's AmisAd/seller tenant holds a matching catalog item with a standing deal: price under Maya's cap, delivery range covering the target city, automatic closing enabled.
3. The buyer application requests matching -> the Matching Fabric acquires a sealed slice from carrier capacity governed by Tom's allocation policies in AmisAd/resource; the environment is created, attested, and jurisdiction-checked.
4. Offers travel into the match environment; Maya's need does not leave it -> the match is computed; need and standing deal satisfy each other; both automatic closing policies permit closing.
5. The match closes inside the environment -> a match record (with settlement instruction) exits; the environment is destroyed; its lifecycle is written to the attestation log.
6. Elena's order board shows a new committed order (need context only, no buyer identity) -> she ships; order state advances matched -> committed -> provisioning -> fulfilled, mirrored to Maya's fulfillment tracking.
7. On fulfillment confirmation, the Settlement Ledger records the four-way split: seller revenue, network share, platform fee, ad partner credit (zero in this campaign-free run).
8. Maya's tracker shows the gift delivered; Tom's settlement report shows the carrier share for hosting this match.

**Target verification point.** Desired state: exactly one settlement record for the match whose splits sum precisely to the match value; buyer-side order state `Delivered` and seller-side order state `Settled` referencing the same match ID; an attestation chain entry proving the match environment was created, attested, executed, and destroyed; and the environment egress log containing **zero** need-content or buyer-identity payloads -- only the match record.

---

<a id="s002fitting-considered-purchase-constraint-fidelity-and-in-person-booking"></a>

## s002.fitting: The dress

**Objective & Priority.** Validate matching correctness under rich constraints (including exclusions) and the human-decision path: shortlist, explicit choice, one-tap booking of an in-person service. **Priority: P0, ranked second** -- this is the flagship user story (Maya's dress); it proves matches *fit* and that the buyer keeps the final say.

**Cross-Refs:** *Personas:* Maya, Elena - *Applications:* AmisAd/buyer, AmisAd/seller - *Foundations:* Matching Fabric, Consent Ledger, Settlement Ledger - *Sequence diagram:* [seq.s002.fitting](design/seq.s002.fitting.md)

**Step-by-Step Sequence**

1. Maya states a need with layered constraints: midi dress, with sleeves, warm-weather fabric, explicit exclusion ("not dusty blue"), fitting available near her office before Friday -- closing policy: manual.
2. Elena's catalog holds several candidate dresses -- some qualifying, at least one dusty blue -- plus bookable fitting slots including Thursday; a second seeded seller offers dresses that violate the deadline or range.
3. Matching runs in a match environment -> only offers satisfying **every** constraint return; the dusty blue dress and the out-of-range seller's offers are absent from the shortlist.
4. Maya reviews the shortlist in AmisAd/buyer -> nothing has closed automatically; system state shows zero commitments.
5. Maya selects one dress and taps to book the Thursday fitting -> the booking commits; Elena's order board shows a fitting appointment with the need context (dress requirements) and nothing about who is coming.
6. Maya attends; Elena marks the fitting fulfilled and the sale closed -> the order advances to settled; the ledger records the split.
7. Throughout, Maya receives exactly two notifications: the shortlist and the booking confirmation -- nothing else.

**Target verification point.** Desired state: the shortlist contains only offers satisfying all stated constraints (assert the excluded color and out-of-range offers are absent); no commitment exists before the buyer's explicit action; after booking, buyer and seller hold consistent appointment records referencing the same match ID with the seller-side record containing no buyer identity; notification log length is exactly two.

---

<a id="s003silence-consent-revocation-and-the-right-to-silence"></a>

## s003.silence: The kill switch

**Objective & Priority.** Validate the kill switch: pausing participation stops matching instantly, withdrawal is honored everywhere, and committed obligations still complete. **Priority: P0, ranked third** -- "nothing about you leaves, and you can leave" is the license to operate; a privacy promise that cannot be revoked is not a promise.

**Cross-Refs:** *Personas:* Maya, Elena - *Applications:* AmisAd/buyer, AmisAd/seller - *Foundations:* Consent Ledger, Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s003.silence](design/seq.s003.silence.md)

**Step-by-Step Sequence**

1. Maya has one order in flight (committed, not yet delivered) and two open needs still matching.
2. Maya pauses participation in AmisAd/buyer's consent controls -> the Consent Ledger records the revocation with a timestamp; enforcement is immediate, not queued.
3. A matching cycle is triggered for her open needs -> the fabric refuses: consent check fails at execution time; no match environment is created for her needs.
4. A seeded seller publishes a new offer that would perfectly fit one of Maya's open needs -> nothing happens; no match, no notification; Maya hears silence.
5. The in-flight order proceeds -> Elena fulfills; the order settles normally; commitments made before revocation are honored.
6. Maya withdraws entirely -> her aggregate-contribution permission ends; subsequent insight aggregation cycles run without any contribution derived from her needs.
7. Maya later resumes participation -> the Consent Ledger records the new grant; the next matching cycle serves her open needs again.

**Target verification point.** Desired state: zero match events and zero created environments for the buyer between the revocation and resumption timestamps (assert against the attestation log's time range); the in-flight order reaches `Settled` normally; the Consent Ledger holds the full immutable grant -> revoke -> re-grant history; and no notification was delivered to the buyer during the paused window.

---

<a id="s004failover-sovereign-slice-allocation-isolation-fault-and-attested-failover"></a>

## s004.failover: The sovereign slice

**Objective & Priority.** Validate the infrastructure story: slices allocate where sovereignty rules demand, an isolation fault destroys the environment rather than risking it, the match retries cleanly, and the incident escalates across party lines. **Priority: P1, ranked fourth** -- the P0 scenarios assume the fabric works; this proves it fails *safe*, which is what regulators and carriers actually buy.

**Cross-Refs:** *Personas:* Tom, Priya - *Applications:* AmisAd/resource, AmisAd/platform - *Foundations:* Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s004.failover](design/seq.s004.failover.md)

**Step-by-Step Sequence**

1. Tom configures allocation policy in AmisAd/resource: two regions with capacity, one jurisdiction-restricted; a seeded buyer's needs carry the restricted jurisdiction.
2. A matching request arrives -> the fabric allocates a slice; jurisdictional constraint evaluated at allocation time places it in the compliant region only, even though the other region has more free capacity.
3. Mid-match, the harness injects an isolation fault into the active slice -> the environment self-terminates immediately; partial state is destroyed with it; the abort is written to the attestation log with the fault reason.
4. Tom's incident queue raises the fault -> telemetry shows the slice terminated; no match record was emitted from the aborted environment.
5. The matching request retries automatically -> a fresh slice allocates in the same compliant region; the match completes; settlement records normally.
6. Because the fault pattern is systemic (harness injects a repeat), Tom escalates the incident to Priya -> AmisAd/platform opens an operations case linked to both attestation entries.
7. Tom's settlement report shows hosting revenue for the completed match only -- no compensation for the aborted environment.

**Target verification point.** Desired state: every allocation for the restricted-jurisdiction buyer resides in the compliant region (assert zero out-of-region attestation entries); the aborted environment's attestation record shows `created -> attested -> aborted -> destroyed` with no egress; exactly one settlement record exists (the successful retry); and the platform incident case references both environment lifecycles.

---

<a id="s005attribution-campaign-boosted-match-edge-creative-serving-and-attribution-credit"></a>

## s005.attribution: The campaign

**Objective & Priority.** Validate the advertising economy end to end: brief -> creative -> campaign -> aggregate targeting -> creative rendered only inside the match environment -> match -> attribution credit for agency and creator. **Priority: P1, ranked fifth** -- this is the revenue engine for the ad-partner side and the proof that attribution survives without tracking.

**Cross-Refs:** *Personas:* Marcel, Kai, Elena, Maya - *Applications:* AmisAd/ads, AmisAd/seller, AmisAd/buyer, AmisAd/insights - *Foundations:* Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s005.attribution](design/seq.s005.attribution.md)

**Step-by-Step Sequence**

1. Marcel, in AmisAd/ads campaign mode, consults the aggregate demand view (published by AmisAd/insights) and creates a campaign for Elena's summer collection: region, need category, budget, flight dates.
2. Marcel issues a creative brief -> it appears in Kai's demand queue in creative studio; Kai accepts, produces the asset, and submits it through revision to approval.
3. Marcel places the approved asset into the campaign -> campaign state becomes active; budget pacing begins.
4. A seeded buyer (Maya) states a need in the campaign's category and region -> matching runs in a match environment; the campaign qualifies Elena's offer for boosted presentation; the creative asset travels **into** the environment and is rendered there, with the offer.
5. Maya's shortlist shows Elena's offer carrying Kai's creative -> she accepts; the match closes; the environment is destroyed.
6. Attribution is computed inside the fabric before destruction -> the match record carries credit assignments: campaign contribution (Marcel's agency) and creative contribution (Kai).
7. The Settlement Ledger distributes the split, now including ad partner credit -> Marcel's attribution report shows one closed match against campaign spend; Kai's Attribution view shows the asset's contribution; neither view contains any buyer-level data.
8. Campaign budget decrements by the match outcome, not by impressions.

**Target verification point.** Desired state: the settlement record for the match includes non-zero ad partner credit split between agency and creator, referencing campaign and asset IDs; agency and creator dashboards show aggregate-only figures consistent with the ledger; the creative asset appears in the environment ingress log and **no buyer signal** appears in any campaign-side view or egress record; budget ledger decrement equals the campaign's per-match commitment.

---

<a id="s006mandate-delegated-procurement-under-a-scoped-mandate"></a>

## s006.mandate: The delegate

**Objective & Priority.** Validate delegated authority end to end: mandate grant, in-scope autonomous action, approval above the per-item limit, principal visibility, and instant revocation. **Priority: P1, ranked sixth** -- delegation is a day-one trust boundary; a mandate that leaks scope or survives revocation would be a privacy breach with the principal's own name on it.

**Cross-Refs:** *Personas:* Maya, Pat, Elena - *Applications:* AmisAd/buyer (delegate mode), AmisAd/seller - *Foundations:* Consent Ledger, Identity & Verification, Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s006.mandate](design/seq.s006.mandate.md)

**Step-by-Step Sequence**

1. Maya grants Pat a mandate in AmisAd/buyer: household-goods category, monthly budget cap, closing authority below a per-item limit, three-month expiry -> the Consent Ledger records the mandate; Identity & Verification confirms Pat as a verified delegate bound to Maya.
2. Pat's delegate workspace now shows Maya as a principal, with the mandate's scope, remaining cap, and expiry visible.
3. Pat states an in-scope need under the per-item limit -> matching runs; the fabric checks the mandate at match time; the match closes on Pat's authority against Elena's standing offer.
4. The match record carries dual attribution (actor: Pat; principal: Maya; mandate reference) -> Maya's activity trail shows the action within moments.
5. Pat states a second in-scope need whose best match exceeds the per-item limit -> the fabric permits the match but not the closing; an approval handoff routes to Maya.
6. Maya approves -> the closing completes, attributed to Maya-via-approval; the trail shows both the request and the decision.
7. Pat attempts an out-of-scope need (outside the mandated category) -> the delegate workspace refuses at submission: no environment is created, nothing reaches matching.
8. Maya revokes the mandate -> the Consent Ledger records revocation; Pat's workspace loses the principal view immediately; a subsequent delegated attempt fails the mandate check.

**Target verification point.** Desired state: every delegated match record carries complete dual attribution resolving to a mandate that was valid at execution time; the closing above the per-item limit exists only after the principal's recorded approval; the out-of-scope attempt produced zero environments and zero ledger entries; and no delegated action of any kind exists after the revocation timestamp.

---

<a id="s007inventory-enterprise-integration-onboarding-and-inventory-truth-matching"></a>

## s007.inventory: The stockroom

**Objective & Priority.** Validate the integration lifecycle: partner verification, sandbox certification, seller-granted scoped credentials, live inventory sync driving matching, and order events returning to the external system. **Priority: P1, ranked seventh** -- matching against stale inventory poisons buyer trust one disappointment at a time; this proves external truth governs matching.

**Cross-Refs:** *Personas:* Alex, Elena, Priya - *Applications:* AmisAd/connect, AmisAd/seller, AmisAd/platform - *Foundations:* Identity & Verification, Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s007.inventory](design/seq.s007.inventory.md)

**Step-by-Step Sequence**

1. Alex registers as an integration partner -> Priya's participant registry verifies identity and standing; Alex gains sandbox access only.
2. Alex builds a connector in a sandbox tenant against the versioned contracts: catalog sync in, inventory deltas in, order-lifecycle webhooks out -> certification checks pass in the sandbox.
3. Elena grants Alex's connector access to her production tenant, scoped to catalog, inventory, and orders -> AmisAd/connect issues credentials with exactly that ceiling.
4. The connector syncs Elena's ERP catalog into her tenant -> offers become matchable; a seeded external sale (at the shop counter) emits an inventory delta -> the last unit of one item goes to zero in AmisAd within the sync window.
5. A seeded buyer states a need fitting the now-out-of-stock item -> matching returns no offer for it (assert), while an in-stock alternative from the same catalog matches normally.
6. The in-stock match closes -> the order-lifecycle webhook delivers each state transition to the ERP; both systems show the same order state at each step, through settlement.
7. The connector attempts an out-of-scope call (e.g., settlement history beyond orders) -> the gateway refuses on credential scope; the attempt is logged.
8. The harness replays a dropped webhook delivery -> the connector converges to the same order state; no duplicate order effects appear (idempotency).
9. Elena revokes the integration grant -> credentials die; the next sync attempt fails authentication; her catalog remains intact and hand-editable.

**Target verification point.** Desired state: no match ever references inventory the external system had already zeroed (check the monotonic source version on each delta); order states in the ERP order replica and AmisAd/seller are identical at every transition; the out-of-scope call is refused and logged with no data returned; replayed deliveries produce no duplicate state; and zero buyer identity or need content appears anywhere in the integration surface's logs or payloads.

---

<a id="s008mediation-zero-knowledge-dispute-mediation-and-settlement-adjustment"></a>

## s008.mediation: The dispute

**Objective & Priority.** Validate support that cannot become surveillance: a delivery dispute resolved from metadata, a minimal consented disclosure when metadata is not enough, and a refund posted as a compensating entry -- with the buyer anonymous throughout. **Priority: P1, ranked eighth** -- support is where privacy promises historically die; this proves the mediation model holds under a real dispute.

**Cross-Refs:** *Personas:* Maya, Sam, Elena, Priya - *Applications:* AmisAd/platform (support desk), AmisAd/buyer, AmisAd/seller - *Foundations:* Consent Ledger, Settlement Ledger - *Sequence diagram:* [seq.s008.mediation](design/seq.s008.mediation.md)

**Step-by-Step Sequence**

1. From a settled order (seeded like s001.fulfillment's), Maya reports non-delivery in AmisAd/buyer -> a support case opens in Sam's queue carrying operational metadata only: order states, timestamps, carrier confirmation, settlement entries.
2. Sam reviews the metadata -> the delivery confirmation conflicts with the buyer's report; the case cannot close on metadata alone.
3. Sam requests a consented disclosure from Maya: the delivery address's confirmation photo reference, scoped to this case, time-boxed -> the request is recorded in the Consent Ledger.
4. Maya grants it -> Sam receives exactly the granted artifact, read-only; the grant, delivery, and expiry are all logged; Maya's identity remains withheld from the case.
5. The evidence supports Maya -> Sam proposes a refund adjustment; Elena reviews the proposal in AmisAd/seller and accepts.
6. The Settlement Ledger posts compensating entries reversing the appropriate splits, referencing the case ID -> both parties' settlement views reflect the adjustment; history remains unedited.
7. Sam records the resolution and closes the case; a recurring-pattern note escalates to Priya's operations queue for root-cause review.
8. The disclosure grant expires -> the artifact is no longer accessible from the case; the harness asserts the access path is gone.

**Target verification point.** Desired state: the case record contains no buyer identity at any point; the disclosure grant in the Consent Ledger shows request -> grant -> delivery -> expiry with scope never exceeded; the adjustment exists solely as compensating entries referencing the case, with original settlement records untouched; and post-expiry access to the disclosed artifact fails.

---

<a id="s009suppression-aggregate-insight-publication-and-the-demand-planning-loop"></a>

## s009.suppression: The forecast

**Objective & Priority.** Validate the ecosystem's only analytical window: demand aggregates released solely above anonymity thresholds, published as demand outlooks that inform seller stocking and campaign planning. **Priority: P2, ranked ninth** -- insight is the growth flywheel, but it must be proven *after* the privacy machinery it depends on, because its central assertion is a suppression, not a feature.

**Cross-Refs:** *Personas:* Dana, Elena, Marcel - *Applications:* AmisAd/insights, AmisAd/seller, AmisAd/ads - *Foundations:* Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s009.suppression](design/seq.s009.suppression.md)

**Step-by-Step Sequence**

1. The harness seeds match activity across two regions: one with need volume well above the anonymity threshold in a category, one with volume deliberately below it.
2. Match environments emit threshold-protected aggregate contributions as they complete -> the aggregation pipeline accumulates per category, region, and time window.
3. Dana opens the demand workbench -> the high-volume region shows rising demand in the category; the below-threshold region shows **no figure at all** -- suppressed, not zeroed, indistinguishable from absent.
4. Dana publishes a demand outlook -> it appears, versioned and dated, in Elena's AmisAd/seller demand-outlook view and Marcel's AmisAd/ads aggregate demand view.
5. Elena adjusts stock for the rising category; Marcel scopes a campaign to the high-demand region -> both act on identical published figures.
6. Dana reviews ecosystem health metrics -> unmet-demand surfacing flags the seeded gap where needs outnumber offers; the flag carries category and region only.
7. The harness queries every published view for any figure derived from the below-threshold region -> none exists anywhere downstream.

**Target verification point.** Desired state: every published aggregate anywhere in the ecosystem satisfies the anonymity threshold (assert the below-threshold region appears in no workbench, outlook, seller view, or campaign view); outlook figures are identical across all consuming applications for the same version; and no query path from any insights surface returns individual-level or below-threshold data.

---

<a id="s010certification-independent-certification-of-the-full-evidence-trail"></a>

## s010.certification: The audit

**Objective & Priority.** Validate that the entire system is *provable*: the auditor independently verifies attestation continuity, residency, consent (all four grant types), and settlement conservation across everything scenarios s001-s009 produced -- and detects deliberate tampering. **Priority: P2, ranked last by dependency, first by consequence** -- it consumes the evidence of every other scenario; it is the capstone that turns nine passing tests into a certifiable system.

**Cross-Refs:** *Personas:* Ingrid, Priya - *Applications:* AmisAd/audit, AmisAd/platform - *Foundations:* Matching Fabric (attestation evidence), Identity & Verification, Consent Ledger, Settlement Ledger - *Sequence diagram:* [seq.s010.certification](design/seq.s010.certification.md)

**Step-by-Step Sequence**

1. With the artifacts of scenarios s001-s009 in place, Ingrid opens AmisAd/audit and starts a certification run scoped to the demo jurisdiction and time range.
2. Attestation continuity -> the run walks the cryptographically chained evidence log end to end: every environment shows a complete lifecycle (created -> attested -> executed/aborted -> destroyed), including s004.failover's aborted slice; chain verification requires no trust in the platform's word.
3. Residency -> every environment's location satisfies the jurisdiction rules in force at its allocation time, including the restricted-jurisdiction allocations of s004.failover.
4. Consent -> every match maps to a valid participation consent at execution time; s003.silence's revocation window contains zero matching activity; s006.mandate's mandate history and s008.mediation's disclosure grant each show grant -> use-within-scope -> termination honored.
5. Settlement conservation -> for every match, splits sum exactly to match value; every adjustment consists of compensating entries referencing a support case; derived balances equal the sum of history; nothing was edited.
6. Tamper check -> the harness injects a modification into a copy of one attestation record -> chain verification flags exactly that record; Ingrid's investigation workspace isolates it and its dependents.
7. Ingrid issues the certification: findings per dimension, the tamper detection documented, the regulator-facing report generated -> Priya receives the findings record in AmisAd/platform.
8. Throughout, the audit application performed no write to any ledger and accessed no personal data -- its own access log proves it.

**Target verification point.** Desired state: the certification run completes with all four dimensions (attestation, residency, consent, settlement) reporting zero unexplained violations across the full scenario corpus; the injected tamper is detected and localized to the modified record; and the audit application's access log shows read-only operations exclusively, with no personal-data scope ever exercised.

---

## Traceability Assurance

Every persona, application, and shared foundation is exercised by at least one core sequence. No orphan components, no unverified workflows.

### Personas × Scenarios

| Persona | Exercised in |
|---------|--------------|
| Maya -- Buyer | s001.fulfillment, s002.fitting, s003.silence, s005.attribution, s006.mandate, s008.mediation |
| Elena -- Seller | s001.fulfillment, s002.fitting, s003.silence, s005.attribution, s006.mandate, s007.inventory, s008.mediation, s009.suppression |
| Tom -- Carrier Administrator | s001.fulfillment, s004.failover |
| Marcel -- Ad Agency Administrator | s005.attribution, s009.suppression |
| Kai -- Creator | s005.attribution |
| Priya -- Platform Operator | s004.failover, s007.inventory, s008.mediation, s010.certification |
| Ingrid -- Trust Auditor | s010.certification |
| Dana -- Demand Analyst | s009.suppression |
| Alex -- Integration Partner | s007.inventory |
| Sam -- Support Agent | s008.mediation |
| Pat -- Delegate | s006.mandate |

### Applications × Scenarios

| Application | Exercised in |
|-------------|--------------|
| AmisAd/buyer | s001.fulfillment, s002.fitting, s003.silence, s005.attribution, s006.mandate, s008.mediation |
| AmisAd/seller | s001.fulfillment, s002.fitting, s003.silence, s005.attribution, s006.mandate, s007.inventory, s008.mediation, s009.suppression |
| AmisAd/resource | s001.fulfillment, s004.failover |
| AmisAd/ads | s005.attribution, s009.suppression |
| AmisAd/insights | s005.attribution (demand view), s009.suppression |
| AmisAd/platform | s004.failover, s007.inventory, s008.mediation, s010.certification |
| AmisAd/audit | s010.certification |
| AmisAd/connect | s007.inventory |

### Shared Foundations × Scenarios

| Foundation | Exercised in |
|------------|--------------|
| Matching Fabric | s001.fulfillment, s002.fitting, s003.silence, s004.failover, s005.attribution, s006.mandate, s007.inventory, s009.suppression, s010.certification (evidence) |
| Identity & Verification | s001.fulfillment (subscriber), s006.mandate (delegate), s007.inventory (workload, partner), s010.certification (audit) |
| Consent Ledger | s001.fulfillment, s002.fitting, s003.silence (revocation), s006.mandate, s008.mediation (disclosure grant), s010.certification (audit) |
| Settlement Ledger | s001.fulfillment, s002.fitting, s003.silence, s004.failover, s005.attribution (ad credit), s006.mandate, s007.inventory, s008.mediation (adjustment), s009.suppression, s010.certification (conservation) |

**Coverage statement.** All 11 personas, all 8 applications, and all 4 shared foundations appear in at least one sequence; the three P0 sequences alone cover the complete core value loop plus the privacy kill switch; and s010.certification closes the loop by independently certifying the evidence produced by every sequence before it.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026 by Alisson Sol et al.
