# AmisAd Verification Scenarios

**Related documents**

- [personas.md](personas.md) identifies the actors.
- [applications.md](applications.md) gives the applications and shared foundations.
- [design.md](design.md) gives the design for the proof of concept (POC). The directory [design/](design/) has one sequence diagram for each scenario.

This document gives the functional requirements for the automatic demonstration of AmisAd on the **Yuruna** verification framework.
Yuruna examines the configuration of the resources for the components and the workloads in the plan.
Each scenario gives the steps in one test **sequence** that Yuruna can find and run.
The description gives the requirements for the sequence.
The POC scripts test parts of these requirements.

**Conventions**

- **Actors** are the personas in [personas.md](personas.md).
  The **applications** and **shared foundations** are those in [applications.md](applications.md).
- **Execution environment.** The sequences can use web, local and mobile interfaces.
  They show what the users and the system do from start to end.
  Temporary limits on the guest environment in Yuruna do not change these requirements.
- **Priorities.** The scenarios are in sequence by priority and then by dependency.
  - `P0` tests orders from a private need to settlement and tests privacy. These results are necessary for all other scenarios.
  - `P1` tests trust boundaries and the business operations necessary for a large system.
  - `P2` tests governance and analysis with evidence from the other scenarios.
- **Target verification point.** For a correct result, Yuruna must find the specified state and, if applicable, cryptographic proof.
  Each assertion refers to data that the test can examine, such as ledger entries, application views and attestation records.
  It does not refer to the internal implementation.

---

<a id="s001fulfillment-intent-driven-edge-match-and-automated-fulfillment"></a>

## s001.fulfillment: The gift

**Objective & Priority.** A private need matches a standing offer automatically.
The test includes fulfillment and settlement for all 4 parties.
**Priority: P0, ranked first.** Private matching, delivery and settlement are necessary for all other scenarios.

**Cross-Refs:** *Personas:* Maya, Elena, Tom - *Applications:* AmisAd/buyer, AmisAd/seller, AmisAd/resource - *Foundations:* Matching Fabric, Identity & Verification, Consent Ledger, Settlement Ledger - *Sequence diagram:* [seq.s001.fulfillment](design/seq.s001.fulfillment.md)

**Step-by-Step Sequence**

1. Maya is a verified subscriber with active consent for participation. In AmisAd/buyer, Maya enters a gift from a wish list, a budget, a city and a deadline for delivery. Maya selects automatic closing.
2. The offer catalog in Elena's AmisAd/seller tenant has the item. The price in the standing offer is less than Maya's limit. Elena offers delivery to the city and selects automatic closing.
3. The buyer application requests a match. Tom's policies in AmisAd/resource control the allocation of carrier capacity. The Matching Fabric selects an edge and starts a match environment. It records attestation and examines the jurisdiction.
4. The offers go into the match environment. Maya's need stays there during the calculation. The need and the standing offer agree. The 2 policies include automatic closing.
5. The match closes in the match environment. A match record with settlement instructions goes out. The Matching Fabric destroys the environment and records its life cycle in the attestation log.
6. Elena's order board shows a new committed order with the need context and no buyer identity. Elena sends the gift. The order states are `matched -> committed -> provisioning -> fulfilled`. Maya's tracker shows the same changes.
7. After confirmation of fulfillment, the Settlement Ledger records seller revenue, the network share, the platform fee and ad partner credit. The credit is zero because the order has no campaign.
8. Maya's tracker shows delivery of the gift. Tom's settlement report shows the share for the carrier that hosted the match.

**Target verification point.** The match has only one settlement record.
The sum of the shares is the match value.
The buyer sees `Delivered` and the seller sees `Settled` for the same match ID.
The attestation chain shows that the environment went through `created -> attested -> executed -> destroyed`.
The egress log contains only the match record, with **zero** payloads that contain need content or buyer identity.

---

<a id="s002fitting-considered-purchase-constraint-fidelity-and-in-person-booking"></a>

## s002.fitting: The dress

**Objective & Priority.** The test includes a shortlist, a decision by the buyer and one tap to book an appointment in person.
**Priority: P0, ranked second.** Maya's dress is the primary example.
Each offer must agree with all conditions and exclusions.
Only Maya can make the decision.

**Cross-Refs:** *Personas:* Maya, Elena - *Applications:* AmisAd/buyer, AmisAd/seller - *Foundations:* Matching Fabric, Consent Ledger, Settlement Ledger - *Sequence diagram:* [seq.s002.fitting](design/seq.s002.fitting.md)

**Step-by-Step Sequence**

1. Maya requests a midi dress with sleeves and fabric for warm weather. Maya gives a color exclusion ("not dusty blue"). The fitting must be near Maya's office before Friday. Maya selects manual approval.
2. Elena's offer catalog has some applicable dresses and a minimum of one dusty blue dress. Elena has appointments for fittings. One is on Thursday. The second seller in the test has offers after the deadline or too far from the office.
3. The match environment returns only offers that agree with **all** conditions. The shortlist has no dusty blue dress and no offers from the seller too far from the office.
4. Maya examines the shortlist in AmisAd/buyer. No match closed automatically. The system shows zero commitments.
5. Maya selects one dress and uses one tap to book the Thursday fitting. The system commits the booking. Elena's order board shows the appointment and dress requirements without the identity of the buyer.
6. Maya goes to the fitting. Elena records fulfillment of the fitting and closes the sale. The order goes to the settled state and the ledger records the shares.
7. Maya receives only 2 notifications, the shortlist and the booking confirmation.

**Target verification point.** All offers on the shortlist agree with all the conditions.
The shortlist has no offers in dusty blue or from a seller too far from the office.
There is no commitment before the buyer makes a selection.
After the booking, the appointment records for the buyer and seller agree and have the same match ID.

The seller's record has no buyer identity.
The notification log has only 2 entries.

---

<a id="s003silence-consent-revocation-and-the-right-to-silence"></a>

## s003.silence: The kill switch

**Objective & Priority.** The kill switch must stop matching immediately.
All services must apply a withdrawal of consent and complete previous commitments.
**Priority: P0, ranked third.** The full system has this privacy objective, "nothing about you leaves, and you can leave".
The buyer can revoke consent at all times.

The POC sends a need envelope to the coordinator.
The envelope includes the request and the budget.
The POC sends these data without encryption.

**Cross-Refs:** *Personas:* Maya, Elena - *Applications:* AmisAd/buyer, AmisAd/seller - *Foundations:* Consent Ledger, Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s003.silence](design/seq.s003.silence.md)

**Step-by-Step Sequence**

1. Maya has one committed order and waits for delivery. Matching continues for 2 open needs.
2. Maya pauses participation with the consent controls in AmisAd/buyer. The Consent Ledger records the revocation and its timestamp. The system applies the revocation immediately without a queue.
3. The test starts a matching cycle for the open needs. The Matching Fabric examines consent at execution time and rejects the request. It starts no match environment for these needs.
4. A seller in the test adds an offer that agrees with one of Maya's open needs. Maya gets no match or notification.
5. Elena fulfills the previous order. Settlement continues as usual for commitments from before the revocation.
6. Maya stops all participation. This stops consent for contributions to aggregates. Subsequent aggregation cycles use no data from the needs of this buyer.
7. Maya starts participation again. The Consent Ledger records the new grant. The next matching cycle includes Maya's open needs again.

**Target verification point.** The test examines the attestation log between the timestamps for revocation and the new grant.
There are zero match events and zero new match environments for the buyer in that interval.
The previous order goes to `Settled` as usual.
The Consent Ledger keeps the full history of `grant -> revoke -> re-grant` without changes.
The buyer receives no notifications during the pause.

---

<a id="s004failover-sovereign-slice-allocation-isolation-fault-and-attested-failover"></a>

## s004.failover: The sovereign slice

**Objective & Priority.** The allocation policy controls placement.
After an isolation fault, the system must destroy the match environment immediately.
The system must try the match again and report the incident across organizations.

**Priority: P1, ranked fourth.** Correct operation is necessary for the P0 scenarios.
Regulators and carriers must also have evidence of safe operation after a fault.

**Cross-Refs:** *Personas:* Tom, Priya - *Applications:* AmisAd/resource, AmisAd/platform - *Foundations:* Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s004.failover](design/seq.s004.failover.md)

**Step-by-Step Sequence**

1. Tom sets the allocation policy in AmisAd/resource. There is capacity in 2 regions. One has a jurisdiction limit. The needs of a buyer in the test have that limit.
2. When it receives the request, the Matching Fabric examines jurisdiction before allocation. It selects an edge only in the permitted region. The other region has more available capacity.
3. The harness injects an isolation fault during each of the first 2 attempts. The match environment stops immediately. The Matching Fabric destroys all state from the attempt. It records the abort and its cause in the attestation log.
4. Tom's incident queue shows the fault. Telemetry shows that the environment stopped. The environment sent no match record.
5. The Matching Fabric automatically tries the request again in a new match environment in the permitted region. The match and settlement complete as usual.
6. The second fault shows a system problem. Tom sends the incident to Priya. AmisAd/platform opens an operations case with links to the 2 attestation entries for the faults.
7. Tom's settlement report shows revenue only for the completed match. The carrier receives no payment for an abort.

**Target verification point.** The attestation log has entries only in the permitted region for this buyer.
Each abort has the sequence `created -> attested -> aborted -> destroyed` with no egress.
There is one settlement record, for the completed match only.
The incident case identifies the life cycles of the 2 environments that had faults.

---

<a id="s005attribution-campaign-boosted-match-edge-creative-serving-and-attribution-credit"></a>

## s005.attribution: The campaign

**Objective & Priority.** The test follows a creative brief through production of an asset, a campaign, a match and attribution.
The campaign uses aggregate data to select its market.
Only the match environment displays the asset with the offer.
**Priority: P1, ranked fifth.** Ad partners must identify the source of revenue without buyer tracking.

**Cross-Refs:** *Personas:* Marcel, Kai, Elena, Maya - *Applications:* AmisAd/ads, AmisAd/seller, AmisAd/buyer, AmisAd/insights - *Foundations:* Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s005.attribution](design/seq.s005.attribution.md)

**Step-by-Step Sequence**

1. In campaign mode in AmisAd/ads, Marcel examines the aggregate demand view from AmisAd/insights. Marcel makes a campaign for Elena's summer collection with the region, need category, budget and flight dates.
2. Marcel sends a creative brief. Kai sees it in the list of briefs in the creative studio. Kai accepts the brief, makes the asset and sends it for revision and approval.
3. Marcel adds the approved asset to the campaign. The campaign becomes active. The system starts to control the rate of expenditure.
4. Maya is the buyer in the test. Maya's need has the category and region of the campaign. The match environment gives Elena's offer a higher position because of the campaign. The creative asset goes **into** the environment, which displays it with the offer.
5. Maya sees Elena's offer with Kai's asset on the shortlist. Maya accepts it and the match closes. The Matching Fabric then destroys the match environment.
6. Before it destroys the environment, the Matching Fabric calculates attribution. The match record gives campaign credit to Marcel's agency and creative credit to Kai.
7. The Settlement Ledger records all shares. These include ad partner credit. Marcel's attribution report shows one closed match and the expenditure for the campaign. Kai's Attribution view shows the contribution of the asset. The 2 views contain no data about a buyer.
8. The match decreases the campaign budget. Impressions have no effect on the budget.

**Target verification point.** The settlement record for the match gives a share of the ad partner credit to the agency and to the creator.
Each share is more than zero and the record identifies the campaign ID and asset ID.
The dashboards for the agency and creator show only aggregates that agree with the ledger.

The ingress log for the match environment shows the creative asset.
All campaign views and egress records contain **no buyer signal**.
The decrease in the budget ledger agrees with the campaign commitment for one match.

---

<a id="s006mandate-delegated-procurement-under-a-scoped-mandate"></a>

## s006.mandate: The delegate

**Objective & Priority.** The test includes a mandate, automatic action in its scope and approval above the limit.
Revocation must stop delegated action immediately.
The principal must see each action.

**Priority: P1, ranked sixth.** Delegation is a trust boundary from the first day.
An action in the principal's name without authority or after revocation is a privacy breach.

**Cross-Refs:** *Personas:* Maya, Pat, Elena - *Applications:* AmisAd/buyer (delegate mode), AmisAd/seller - *Foundations:* Consent Ledger, Identity & Verification, Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s006.mandate](design/seq.s006.mandate.md)

**Step-by-Step Sequence**

1. In AmisAd/buyer, Maya gives Pat a mandate for household goods with a monthly budget limit. Pat can close a match below the limit for each item. The mandate expires after 3 months. The Consent Ledger records the mandate. Identity & Verification shows Pat as a verified delegate for Maya.
2. Pat's delegate workspace shows Maya as the principal. It shows the scope, available budget and expiration of the mandate.
3. Pat enters a need below the limit for one item in the permitted category. At match time, the Matching Fabric examines the mandate. The match with Elena's standing offer closes on Pat's authority.
4. The match record identifies Pat as the actor, Maya as the principal and the applicable mandate. Maya's activity trail shows the action almost immediately.
5. Pat enters a second need in the permitted category. The first match in order of preference is above the limit for one item. The Matching Fabric finds the match, prevents closing and sends an approval request to Maya.
6. Maya approves the request. The match closes with attribution to Maya through approval. The trail shows the request and the decision.
7. Pat enters a need in a different category. The delegate workspace rejects it immediately. No match environment starts and the Matching Fabric receives no request.
8. Maya revokes the mandate. The Consent Ledger records the revocation. Pat's workspace stops the display of the principal view immediately. The system rejects the next attempt to use the mandate.

**Target verification point.** Each record for a delegated match identifies the actor, the principal and a mandate in effect at execution time.
The match above the limit closes only after the system records approval from the principal.
For the request in a different category, there are zero match environments and zero ledger entries.
There is no delegated action after the timestamp of revocation.

---

<a id="s007inventory-enterprise-integration-onboarding-and-inventory-truth-matching"></a>

## s007.inventory: The stockroom

**Objective & Priority.** The test includes partner verification, sandbox certification and credentials with limits from the seller.
Inventory updates from the external system control matching.
Order events go back to that system.
**Priority: P1, ranked seventh.** Accurate inventory data is necessary for buyers to trust the system.

**Cross-Refs:** *Personas:* Alex, Elena, Priya - *Applications:* AmisAd/connect, AmisAd/seller, AmisAd/platform - *Foundations:* Identity & Verification, Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s007.inventory](design/seq.s007.inventory.md)

**Step-by-Step Sequence**

1. Alex registers as an integration partner. Priya's participant registry examines identity and standing. Alex gets access only to the sandbox.
2. Alex makes a connector in a sandbox tenant with the applicable versions of the contracts. The connector sends catalog data and inventory updates and receives webhooks for order events. The sandbox certifies the connector.
3. Elena gives the connector access to the production tenant only for the catalog, inventory and orders. AmisAd/connect supplies credentials with these limits.
4. The connector copies Elena's offer catalog from the enterprise resource planning (ERP) system to the tenant. The offers are available for matching. The test simulates a sale of the last unit of one item at the shop counter. The ERP system sends an inventory update. Stock in AmisAd goes to zero before the end of the synchronization interval.
5. A buyer in the test enters a need for that item. The test finds no offer for the item. The buyer gets a match for an alternative in stock in the same offer catalog.
6. The match closes. A webhook sends each change of order state to the ERP system. The 2 systems show the same state at each step through settlement.
7. The connector makes a request that the grant does not include, for example, for settlement history other than orders. The gateway examines the scope of the credentials, rejects the request and records the attempt.
8. The harness sends a webhook again after a delivery failure. The connector gets the same order state. A duplicate delivery does not change the order (idempotency).
9. Elena revokes the grant. Authentication rejects the credentials at the next synchronization. The catalog stays the same and Elena can change it manually.

**Target verification point.** No match refers to an item after the external system sets its stock to zero.
The test examines the **inventory source version** (`delta_ts`) on each update.
Each change in stock must have a higher version.
For the same version, `seller-svc` accepts only the same stock.
The POC test uses a timestamp for the version.

At each change, the ERP copy of the order and AmisAd/seller show the same state.
The gateway rejects and records the request for other data. It sends no data.
A duplicate delivery causes no duplicate state.
No log or payload for the integration contains buyer identity or need content.

---

<a id="s008mediation-zero-knowledge-dispute-mediation-and-settlement-adjustment"></a>

## s008.mediation: The dispute

**Objective & Priority.** The test uses metadata for a delivery dispute.
If the metadata is not sufficient, the buyer can give consent for the minimum necessary disclosure.
The refund uses compensating entries and the buyer stays anonymous.
**Priority: P1, ranked eighth.** Support staff must close disputes without surveillance of the buyer.

**Cross-Refs:** *Personas:* Maya, Sam, Elena, Priya - *Applications:* AmisAd/platform (support desk), AmisAd/buyer, AmisAd/seller - *Foundations:* Consent Ledger, Settlement Ledger - *Sequence diagram:* [seq.s008.mediation](design/seq.s008.mediation.md)

**Step-by-Step Sequence**

1. The test starts with a settled order as in s001.fulfillment. In AmisAd/buyer, Maya reports a delivery failure. A support case opens in Sam's queue with only metadata about the order. This includes order states, timestamps, carrier confirmation and settlement entries.
2. Sam examines the metadata. The delivery confirmation and the buyer's report do not agree. Sam cannot close the case without more data.
3. Sam requests Maya's consent to see the reference to the confirmation photo for the delivery address. Access has a time limit and applies only to this case. The Consent Ledger records the request.
4. Maya gives consent. Sam gets read access only to the specified artifact. The system records the grant, delivery and expiration. The case contains no information about Maya's identity.
5. The evidence agrees with Maya's report. Sam sends a proposal for a refund. Elena examines and accepts the proposal in AmisAd/seller.
6. The Settlement Ledger adds compensating entries with the case ID to reverse the applicable shares. The settlement views for Maya and Elena show the adjustment. The previous entries stay the same.
7. Sam records the resolution and closes the case. A note about this problem in previous cases goes to Priya's operations queue for analysis of the cause.
8. After expiration of the grant, Sam cannot get the artifact through the case. The harness makes sure that this access path is not available.

**Target verification point.** From start to end, the case record contains no buyer identity.
The Consent Ledger shows `request -> grant -> delivery -> expiry` for the disclosure.
Access stays in the scope of the grant.

Only the compensating entries with the case ID make the adjustment.
The initial settlement records stay the same.
After expiration, the system rejects access to the artifact.

---

<a id="s009suppression-aggregate-insight-publication-and-the-demand-planning-loop"></a>

## s009.suppression: The forecast

**Objective & Priority.** Analysis uses only demand aggregates at or above the anonymity threshold.
Sellers and agencies use the published demand outlooks to plan inventory and campaigns.
**Priority: P2, ranked ninth.** Demand analysis helps business growth.
The privacy tests must come before the suppression test.

**Cross-Refs:** *Personas:* Dana, Elena, Marcel - *Applications:* AmisAd/insights, AmisAd/seller, AmisAd/ads - *Foundations:* Matching Fabric, Settlement Ledger - *Sequence diagram:* [seq.s009.suppression](design/seq.s009.suppression.md)

**Step-by-Step Sequence**

1. The harness prepares matches for one category in 2 regions. In one region the number of needs is much higher than the anonymity threshold. In the other region the number is below the threshold.
2. At the end of each match, the match environment sends a contribution with threshold protection. The aggregation pipeline adds the contributions for each category, region and time interval.
3. Dana opens the demand workbench. It shows an increase in demand for the category in the first region. For the second region, it shows **no value**. The workbench does not show zero. The result looks the same as missing data.
4. Dana publishes a demand outlook with a version and date. Elena sees it in the demand outlook view in AmisAd/seller. Marcel sees it in the aggregate demand view in AmisAd/ads.
5. Elena changes the stock for the category with the increase in demand. Marcel selects the region with high demand for a campaign. They use the same published values.
6. Dana examines the system health metrics. The flag for unmet demand shows where the test has more needs than offers. The flag gives only the category and region.
7. The harness queries each published view. No view contains a value from the region below the threshold.

**Target verification point.** All published aggregates are at or above the anonymity threshold.
The workbench, outlooks, seller views and campaign views do not show the region below the threshold.
For the same version, all applications show the same values from the outlook.
No query to an insights interface gives data for one person or for a group below the threshold.

---

<a id="s010certification-independent-certification-of-the-full-evidence-trail"></a>

## s010.certification: The audit

**Objective & Priority.** The auditor independently examines all the evidence from scenarios s001 to s009.
The checks include attestation continuity, residency, consent for all 4 grant types and conservation of settlement amounts.
The auditor must also find a change that the harness makes for the tamper check.
**Priority: P2, ranked last by dependency, first by consequence.**
The results of the 9 tests supply the evidence for certification.

In the POC, each scenario starts from a snapshot.
The certification script prepares new test data for these checks.

**Cross-Refs:** *Personas:* Ingrid, Priya - *Applications:* AmisAd/audit, AmisAd/platform - *Foundations:* Matching Fabric (attestation evidence), Identity & Verification, Consent Ledger, Settlement Ledger - *Sequence diagram:* [seq.s010.certification](design/seq.s010.certification.md)

**Step-by-Step Sequence**

1. With the results of s001 to s009 available, Ingrid opens AmisAd/audit. Ingrid starts certification for the jurisdiction and time interval of the demonstration.
2. For attestation continuity, the application examines all the cryptographic links in the evidence log. Each environment has a full life cycle (`created -> attested -> executed/aborted -> destroyed`). This includes the aborts in s004.failover. The auditor can examine the chain independently of the platform.
3. For residency, each match environment must be in a permitted location at the time of allocation. The check includes the jurisdiction limits in s004.failover.
4. For consent, each match has a participation grant in effect at execution time. No matching occurred during the pause in s003.silence. The mandate in s006.mandate and the disclosure in s008.mediation show `grant -> use-within-scope -> termination honored`.
5. For settlement, the sum of the shares for each match is the match value. Each adjustment uses compensating entries that identify a support case. Each balance is the sum of the entries in its history. No entry changed.
6. For the tamper check, the harness changes a copy of one attestation record. The chain check identifies only that record. Ingrid's investigation workspace isolates it and all its dependent records.
7. Ingrid supplies the certification with results for each of the 4 checks and a record of the tamper detection. The application makes a report for the regulator. Priya receives the results in AmisAd/platform.
8. The access log shows that the audit application did not write to the ledgers or read personal data.

**Target verification point.** For all scenarios, certification shows zero unexplained violations for attestation, residency, consent and settlement.
The tamper check identifies the record that the harness changed.
The access log for the audit application shows only read operations and no access to personal data.

---

## Traceability Assurance

Each persona, application and shared foundation has a part in a minimum of one core sequence.
The sequences include checks for all components and workflows.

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

**Coverage statement.** The sequences include all 11 personas, 8 applications and 4 shared foundations.
The 3 P0 sequences include the full process from a need to settlement and the privacy kill switch.
In the design for s010.certification, the auditor independently certifies the evidence from each previous sequence.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
