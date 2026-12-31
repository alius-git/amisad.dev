# AmisAd/buyer — POC design

> The buyer client sends a need envelope to the coordinator. The match environment reads the envelope on an edge VM.

See [../design.md](../design.md#9-diagrams) - [../applications.md](../applications.md#amisadbuyer). Dashed = designed, not built. Every box except fabric-coordinator and ledger-svc is part of the buyer clients (the `buyer-client` CLI and the Flutter app).

```mermaid
flowchart TD
    needs["Needs, shortlists, bookings"]
    policy["Closing policy<br/>automatic closing or manual approval"]
    delegate["Delegate mode<br/>acts on a principal's mandate"]
    consent["Consent & mandate controls"]
    vault["Personal data vault<br/>needs - history - preferences"]
    coordinator["fabric-coordinator<br/>the buyer's only surface"]
    ledger["ledger-svc<br/>consent - mandates"]

    needs -.-> vault
    consent -.-> vault
    policy -->|"in the need envelope"| needs
    delegate -->|"principal + mandate scope"| needs
    consent -->|"grants - revocations - mandates - disclosures"| coordinator
    needs -->|"need envelope"| coordinator
    coordinator -->|"shortlist - match - booking confirmed - order status"| needs
    coordinator -->|"records under a buyer pseudonym"| ledger

    classDef planned stroke-dasharray: 5 5
    class vault planned
```

**POC notes**

- **Two clients, one contract.** `buyer-client` is the buyer CLI, written in Rust -- needs, shortlists, bookings, consent, mandates, delegated needs, approvals, disclosure grants, the activity trail. The side-loaded Flutter app carries the need -> match -> status path over the same APIs for the by-hand demo. Both authenticate with an `identity-mock` actor token.
- **No buyer backend service exists,** and the coordinator is the client's only surface. Consent and mandate records reach `ledger-svc` through it, under a buyer pseudonym the coordinator derives from the verified actor. Thus, the ledger never sees a name. The vault is the design's device-resident store. The POC clients keep their working state in process instead. Durable encrypted storage -- with backup as user-held key escrow, never a server copy -- is a growth-path item.
- **The need envelope** contains the request as a JSON string.
  The coordinator does not parse the string. It sends the string to the match environment.
  The prototype does not encrypt the string.
  The plan for a subsequent version includes encryption and matches on the device.
  For an automatic match, the match record includes the context that the buyer supplies.
- **Closing policy travels with the need.** The match environment reads the closing policy in the need envelope.
  For automatic closing, the match environment makes the commitment.
  For manual approval, it gives the buyer a shortlist.
  In `s002.fitting`, the test makes sure that only the booking makes a commitment.

  For a delegate, the coordinator always sets the policy to manual approval.
  It uses the limit for each item and the monthly budget in the mandate.
  If the match environment closes the match automatically, the coordinator rejects the result.
  It does not use the consent or make an order.
  The auditor can then identify the settlement instruction without an order.
- **Delegate mode** identifies the principal for each request.
  The coordinator keeps the category, limit for each item, monthly budget and end time of the mandate.
  It examines the mandate before it sends the request.
  If the mandate does not include the request, no match environment starts.

  Above the limit or the available budget, the principal must give approval for the match.
  At approval, the coordinator examines the mandate again.
  It rejects approval after the end time or after a new grant for a different category.

  Without the approval step, the match can stay open after an error during closing.
  For a retry, the delegate must use the same need envelope, jurisdiction and principal.
  The coordinator continues with the same match unless the seller rejected the order or the principal revoked the mandate.
  The activity trail for the principal identifies the principal and the delegate for each closing.

  The coordinator uses the mandate to identify the principal for the delegate.
  The prototype uses an actor token.
  The plan for a subsequent version includes this relation in the token.
- **Notifications** are a per-handle log on the coordinator that the client polls. The silence assertions (s002/s003) count its entries.

**Scenario coverage:** every scenario except s009.suppression -- s001.fulfillment, s002.fitting, s003.silence, s004.failover, s005.attribution, s006.mandate, s007.inventory, s008.mediation, s010.certification.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.

[Design](../design.md) | [Design overview](README.md)
