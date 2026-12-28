<a id="s001fulfillment-sequence--intent-driven-edge-match-and-automated-fulfillment"></a>

# s001.fulfillment sequence — The gift

> One sentence: automatic closing matches a private need to a standing offer in a match environment and settles across all four parties -- the golden path.

See [../design.md](../design.md#9-diagrams) - [s001.fulfillment](../scenarios.md#s001fulfillment-intent-driven-edge-match-and-automated-fulfillment). Tom is folded into resource-svc (the carrier share he would read is a party in the recorded split). Maya is folded into the buyer client (buyer-client plays her).

```mermaid
sequenceDiagram
    participant BuyerApp as Buyer client
    participant Coordinator as fabric-coordinator
    participant ResourceSvc as resource-svc
    participant SellerSvc as seller-svc
    participant SliceRT as slice-runtime
    participant LedgerSvc as ledger-svc
    actor Elena

    Note over BuyerApp,Elena: Seeded - Maya verified with active consent, Elena holds a standing deal with automatic closing
    BuyerApp->>BuyerApp: Maya states need - gift, buyer budget, city, deadline, automatic closing
    BuyerApp->>Coordinator: Sealed need envelope
    Coordinator->>ResourceSvc: Placement request for buyer jurisdiction
    ResourceSvc-->>Coordinator: Compliant slice allocation
    Coordinator->>SellerSvc: Fetch the jurisdiction's catalog
    SellerSvc-->>Coordinator: Candidate offers
    Coordinator->>SliceRT: Create attested environment - envelope and offers travel in
    SliceRT->>SliceRT: Match computed - both automatic closing policies permit
    SliceRT->>LedgerSvc: Attestation lifecycle + settlement instruction
    SliceRT->>ResourceSvc: Lifecycle telemetry
    SliceRT-->>Coordinator: Match record - environment destroyed on completion
    Coordinator->>SellerSvc: Committed order - need context, no buyer identity
    Coordinator-->>BuyerApp: Match result with pseudonymous order handle
    Elena->>SellerSvc: Ship - order advances through provisioning to fulfilled
    SellerSvc->>LedgerSvc: Fulfillment confirmed - four-way split recorded, order settles
    BuyerApp->>Coordinator: Poll order status on the handle
    Coordinator-->>BuyerApp: Delivered - read through from the seller order, pseudonymous
    Note over BuyerApp,Elena: Yuruna asserts - one settlement record summing to match value, Delivered/Settled states share one match ID, attestation chain complete, zero need or identity egress, and the ledger and order rows survive a pod restart
```

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.

[Design](../design.md) | [Design overview](README.md)
