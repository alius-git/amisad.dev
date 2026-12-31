# AmisAd/platform — POC design

> platform-svc provides an operations console for Priya and a support desk for Sam. The registry, settlement oversight, and dispute machinery live there without any path into match content.

See [../design.md](../design.md#9-diagrams) - [../applications.md](../applications.md#amisadplatform). Dashed = designed, not built. The incident cases, the support desk and the planned registry box are part of platform-svc (amisad-core). The support desk includes the disclosure flow (request -> grant -> delivery -> expiry). The planned participant registry box includes the settlement oversight (reconciliation, anomaly detection). The identity-mock check on Sam's case writes is in the POC notes.

```mermaid
flowchart TD
    incidents["Operations cases<br/>linked by environment id"]
    cases["Support desk<br/>operational metadata only"]
    registry["Participant registry<br/>+ settlement oversight"]
    escalations["Operator escalations<br/>resource-svc incidents - audit-svc findings"]
    spa["SPA - platform module<br/>operations console / support desk"]
    coordinator["fabric-coordinator"]
    ledger["ledger-svc"]

    spa -.-> registry
    spa -.-> cases
    escalations -->|"summary + the environment IDs it links"| incidents
    coordinator -->|"granted artifact + expiry, after recording the consent"| cases
    ledger -.->|"settlement entries - metadata"| registry
    cases -->|"refund on a case - compensating entries, with the ledger write token"| ledger
    cases -.->|"adjustment proposals -> compensating entries"| ledger

    classDef planned stroke-dasharray: 5 5
    class registry planned
```

**POC notes**

- **Two workspaces, one service:** the operations console holds operations cases, the support desk holds buyer-reported cases and their disclosures. Both are separated by route today, and the support desk's writes take only Sam's identity token. Scoping both workspaces to Priya's and Sam's role claims, and writing every action to an operator action log, is the growth-path step.
- **Zero-knowledge is structural:** case records reference orders, environments, and settlement entries by ID. There is no join path from a case to buyer identity -- the record has no such field (s008.mediation asserts the case record is identity-free throughout).
- **Escalation is deliberately inbound.** For an escalation, nothing in this service reaches into another. An abort pattern in Tom's incident queue and a certification finding from Ingrid both arrive as posted cases. These cases carry only a summary, its source, and the environment IDs they link. This is what keeps the operations console free of any path into match content.
- **Disclosure is a two-service flow:** Sam requests it here, and the buyer grants it through the coordinator. The coordinator records the grant on the consent ledger under the buyer pseudonym before delivering the artifact here with its expiry. This service then serves that one artifact read-only until the expiry passes, after which the access path returns gone rather than forbidden (s008.mediation step 8).
- **Adjustments are posted to ledger-svc** as compensating entries referencing the case, so history is never edited. Sam refunds a case through this service (`POST /v1/support/cases/refund` with the case id). The refund reverses the match recorded on the case, whatever the request body says. The ledger's answer is relayed as given, and an identical replay answers 200 with the prior outcome. ledger-svc takes appends only with the ledger write token the deploy step makes for each build. This service is one of its holders, so Sam's refund reaches the ledger only through this service.

  The support case writes -- opening a case, requesting a disclosure, refunding and resolving -- need Sam's identity-mock token. This service verifies it with identity-mock, as the coordinator verifies buyers. It refuses a token that identity-mock does not accept (401 `unverified_actor`) or one for another actor (403 `support_agent_required`) before anything changes. That check binds the write to the actor `sam`, not to an authenticated person.

  identity-mock, the same mock identity every persona uses, issues a token for any actor on request with no credential (NodePort 30084). Thus, anyone who can reach the node can still mint Sam's token, open a case for any match and refund it once. That is the one refund per match the ledger allows. Case reads stay open.

  The coordinator's delivery of a buyer's disclosure grant acts for the buyer, not Sam. Thus, it carries the per-build ledger write token both services hold instead, and this service refuses a delivery without it (401 `grant_token_required`). Authenticating the support agent, and a role claim in place of the fixed actor, are the growth-path step above. Routing adjustments as proposals the counterparty accepts in their own application -- with the entries posted only on acceptance -- is designed but not built.
- **Anomaly detection** over settlement and case metadata (rates, conflicts, repeat patterns) is designed as rule-based, with statistical models on the growth path. In the POC the recurring pattern is spotted by the operator, who escalates it as a case.

**Scenario coverage:** s004.failover, s008.mediation, s010.certification.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.

[Design](../design.md) | [Design overview](README.md)
