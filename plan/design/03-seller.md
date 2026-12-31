# AmisAd/seller — POC design

> seller-svc runs the multi-tenant catalog, inventory, and order state machine that matching consumes and settlement pays. They are fed by hand through the `/v1` API, by the SPA module once it exists, or by connectors through AmisAd/connect.

See [../design.md](../design.md#9-diagrams) - [../applications.md](../applications.md#amisadseller). Each box is part of seller-svc (amisad-core), but not fabric-coordinator, connect-svc, ledger-svc and insights-svc. The catalog box includes the inventory. The diagram does not show the SPA seller module, because it is only a placeholder page.

```mermaid
flowchart TD
    catalog["Catalog & inventory"]
    orders["Order state machine<br/>committed->provisioning->settled"]
    outlook["Demand-outlook view"]
    coordinator["fabric-coordinator"]
    connect["connect-svc"]
    ledger["ledger-svc"]
    insights["insights-svc"]

    coordinator -->|"fetch region catalog"| catalog
    coordinator -->|"create order - read status"| orders
    catalog -->|"offer published -- a new offer may fit an open need"| coordinator
    connect -->|"connector catalog + inventory deltas"| catalog
    orders -->|"every state transition, mirrored to the ERP"| connect
    orders -->|"fulfilled confirms the split"| ledger
    insights -->|"published outlook version"| outlook
```

**POC notes**

- **Multi-tenant from day one:** tenant ID on offers/orders, inventory ownership through the referenced offer, immutable offer ownership, and a required matching tenant on inventory updates. Scenario seeds create Elena plus a deliberately out-of-range seller, and s002.fitting asserts that this seller is filtered.
- **Matchability is the catalog's contract:** offers carry structured attributes (price, exclusion-relevant fields like color, reach, fitting slots, standing-deal terms) so environments evaluate them without interpretation. Inventory is per-offer stock with a monotonic version. An offer whose stock is zero is left out of the region catalog the coordinator fetches, and an offer with no stock entry stays matchable.
- **The order state machine starts at `committed`:** a closed match creates the order already committed, and the seller advances it through `provisioning` to `fulfilled`. The state `settled` is reached only internally, when the ledger confirms the split -- never by request. Illegal transitions are refused. Fulfillment is a requested transition: failed ledger confirmation returns 503 and preserves the prior state, and successful or previously confirmed settlement persists `settled`. A retry also repairs an older `fulfilled` row. Identical order creation returns the current order without another event.
- **Both outbound events are detached, with a bounded resend** -- offer publication to the coordinator, order transitions to connect-svc. Detachment is load-bearing: the coordinator's matching cycle calls back into this catalog, so a synchronous notify would deadlock the pair. A transport error or a 5xx is resent after 1, 2, 4 and 8 seconds (five attempts, at most 15 seconds of waiting), but other refusals are logged once and not resent. Resending is safe because both consumers tolerate the repeat: connect-svc drops a repeated delivery and never moves an ERP order replica backwards. A matching cycle removes each need it matches, so a repeated offer event dispatches the still-open needs again but never matches or orders one twice. The events carry the `orders.*` / `inventory.*` payloads JetStream will carry later, and the seller never blocks on either consumer.
- **Match notifications contain need context only** -- the seller-side record has no buyer identity field at all, so s002.fitting's assertion is structural, not filtered.
- **Integration grants live in connect-svc,** not here: seller-svc exposes no grant surface, and revocation there kills sync while this catalog stays intact and hand-editable (s007.inventory steps 3, 9).
- **Catalog, orders, and inventory are durable.** Offers, orders, and inventory stock/version write through to PostgreSQL and reload on start. Older or conflicting inventory versions are rejected. The chart requires one replica with `Recreate` because the service caches state. With no `DATABASE_URL` the same binary runs in-memory, which is how the unit tests stay hermetic.
- **The demand-outlook view is a thin read** of a published insights outlook version, so Elena's figures and Marcel's are identical by construction (s009.suppression).

**Scenario coverage:** s001.fulfillment, s002.fitting, s003.silence, s005.attribution, s006.mandate, s007.inventory, s008.mediation, s009.suppression.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.

[Design](../design.md) | [Design overview](README.md)
