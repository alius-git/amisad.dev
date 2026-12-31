# AmisAd/ads — POC design

> ads-svc runs campaigns and the creative studio as two role-scoped modes over one marketplace core. Creative is rendered only inside match environments, and credit arrives only from the fabric when a boosted match closes.

See [../design.md](../design.md#9-diagrams) - [../applications.md](../applications.md#amisadads). Dashed = designed, not built. Each box is part of ads-svc (amisad-core), but not insights-svc, fabric-coordinator and ledger-svc. The creative studio box contains the brief marketplace (Kai's briefs) and the asset store. The diagram does not show the SPA ads module, because it is only a placeholder page.

```mermaid
flowchart TD
    campaigns["Campaign workspace<br/>budget - pacing - aggregate targeting"]
    studio["Creative studio<br/>briefs - assets"]
    attribution["Attribution reports<br/>ad partner credit"]
    demand["Demand view<br/>published demand outlook, read through"]
    insights["insights-svc"]
    coordinator["fabric-coordinator"]
    ledger["ledger-svc"]

    studio -->|"placing an approved asset activates the campaign"| campaigns
    insights -->|"published demand outlook version"| demand
    coordinator -->|"fetch active campaigns for the region"| campaigns
    coordinator -->|"credit assignment on close: campaign + asset"| attribution
    attribution -->|"budget decrements by the per-match commitment"| campaigns
    ledger -.->|"the same split, recorded independently"| attribution
```

**POC notes**

- **Two modes, one service:** the agency tenant and the creator account work the same APIs from different ends. These are campaign and brief routes for Marcel, and asset routes and the Attribution view for Kai. Scoping those routes by a role claim in the token is a growth-path step. The POC separates the modes by route, not by credential.
- **Creative travels into the environment:** the coordinator fetches the region's active campaigns and ships them into the match environment with the offers. The environment is where a campaign qualifies an offer and the creative is rendered (s005.attribution asserts the asset in the environment's ingress log and no buyer signal anywhere campaign-side).
- **Attribution is computed in the fabric**, not here. This service records the credit assignment the coordinator posts when a boosted match closes, keyed by campaign, asset, and an opaque match id. There is no code path from campaign data to any individual match participant. The reports of this service carry only aggregate totals and per-match credit records keyed by the opaque match id, with no buyer field.
- **Budget pacing decrements on match outcomes**, never on impressions. The campaign budget is enforced at attribution time -- a commitment the remaining budget cannot fund is refused rather than booked. The POC asserts the decrement equals the per-match commitment.
- **Campaign timing** is an optional start time and an optional end time.
  The service gives the campaign to the coordinator only between these times.
  A match that the buyer accepts after the end time keeps its credit, because the campaign boosted the offer before that time.
- **Asset store** is metadata plus a creative reference for the POC, and an asset lands approved. The brief -> draft -> approved -> placed lifecycle and revision history are the design. Only approval-to-placement is exercised, and placement is what activates the campaign.

**Scenario coverage:** s005.attribution, s009.suppression.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.

[Design](../design.md) | [Design overview](README.md)
