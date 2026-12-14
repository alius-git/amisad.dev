# AmisAd/buyer — POC design

> One sentence: the buyer client holds the only copy of personal data and reaches the ecosystem exclusively through need envelopes, consent records, and pseudonymous order channels -- never through a buyer backend.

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
    policy -->|"sealed inside the envelope"| needs
    delegate -->|"principal + mandate scope"| needs
    consent -->|"grants - revocations - mandates - disclosures"| coordinator
    needs -->|"need envelope, opaque to every core service"| coordinator
    coordinator -->|"shortlist - match - booking confirmed - order status"| needs
    coordinator -->|"records under a buyer pseudonym"| ledger

    classDef planned stroke-dasharray: 5 5
    class vault planned
```

**POC notes**

- **Two clients, one contract.** `buyer-client` is the buyer CLI, written in Rust -- needs, shortlists, bookings, consent, mandates, delegated needs, approvals, disclosure grants, the activity trail. The side-loaded Flutter app carries the need -> match -> status path over the same APIs for the by-hand demo. Both authenticate with an `identity-mock` actor token.
- **No buyer backend service exists,** and the coordinator is the client's only surface: consent and mandate records reach `ledger-svc` through it, under a buyer pseudonym the coordinator derives from the verified actor, so the ledger never sees a name. The vault is the design's device-resident store; the POC clients keep their working state in process instead, and durable encrypted storage -- with backup as user-held key escrow, never a server copy -- is a growth-path item.
- **Matching path:** the client wraps each need in an envelope addressed to the match environment; the coordinator carries it as an opaque string it never parses and routes it; core services never see the contents. In the POC the envelope is the need's plain JSON, opaque only because nothing upstream parses it; envelope cryptography is a growth-path item. On-device matching is deferred (POC always uses edge slices) behind the same envelope contract.
- **Closing policy travels with the need,** sealed in the envelope, and the environment applies it: automatic closing commits inside the environment, while manual approval returns a shortlist for an explicit decision (s002.fitting asserts nothing commits without one, then that the booking is the commitment). A delegated need is the exception: the coordinator dispatches it for manual approval whatever the envelope says, because closing under a mandate is decided against the per-item limit the coordinator holds, and a match the environment closes anyway is refused with no consent use or order recorded for it, which leaves the environment's own settlement instruction for the auditor to report as unbacked.
- **Delegate mode** names the principal on every delegated need. Mandate scope -- category, per-item limit, expiry -- lives in the coordinator and is checked *before* dispatch, so an out-of-scope need creates no environment; a match above the per-item limit stays pending approval until the principal's recorded approval, which the mandate must still cover when it is given (an approval after expiry, or after a re-grant for another category, is refused); a closing within the per-item limit that fails part-way stays pending, so the delegate's retry of the same need -- the same sealed envelope for the same jurisdiction and principal -- resumes it with the same match instead of dispatching anew, unless the seller refused the order outright or the mandate was revoked in between; and every closing carries dual attribution to the principal's activity trail. Binding the delegate to the principal in the token itself is a growth-path item; the POC issues an ordinary actor token and enforces the binding in the mandate.
- **Notifications** are a per-handle log on the coordinator that the client polls; the silence assertions (s002/s003) count its entries.

**Scenario coverage:** every scenario except s009.suppression -- s001.fulfillment, s002.fitting, s003.silence, s004.failover, s005.attribution, s006.mandate, s007.inventory, s008.mediation, s010.certification.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026 by Alisson Sol et al.

[Design](../design.md) | [Design overview](README.md)
