# How to read the AmisAd diagrams

The [diagram index](README.md) has links to the components and the 10 scenarios.
Each page gives its purpose and references.
The notes for the proof of concept describe the [code](../../poc/README.md).

## Components and topology

The overview shows 7 groups of components.
The diagram for the lab shows the development host, build VM, cluster VM, 2 edge regions, stash service and device.

| Component | Function |
| --- | --- |
| Buyer | The clients send requests, policies, mandates and consent through the coordinator. |
| Seller | `seller-svc` keeps the catalog, stock, orders and demand outlook. |
| Resource | `resource-svc` selects an edge for each match and uses telemetry to identify incidents. |
| Advertising | `ads-svc` manages campaigns, assets, credits and demand data. |
| Insights | `insights-svc` calculates totals and applies the anonymity threshold. |
| Platform | `platform-svc` manages incidents, support cases and refunds. |
| Audit | `audit-svc` reads the ledgers and does 4 checks for certification. |
| Connect | `connect-svc` limits access to data and keeps a copy of the orders. |

## Scenario sequences

Each [scenario](../scenarios.md) starts with the initial conditions.
The diagram shows the messages in sequence up to the result that Yuruna examines.
Each service has an application page or a box on a related page.

| Scenario | Result |
| --- | --- |
| `s001.fulfillment` | An edge finds a match. A settlement gives each of 4 parties a share. |
| `s002.fitting` | The buyer gets a shortlist before the booking. |
| `s003.silence` | A pause prevents new matches. Previous orders can continue. |
| `s004.failover` | The coordinator tries the request again in a permitted region after an isolation fault. |
| `s005.attribution` | The agency and the creator get credit for a match. |
| `s006.mandate` | The principal must approve a price above the limit for the delegate. |
| `s007.inventory` | A connector updates the inventory within the limits of its grant. |
| `s008.mediation` | Support uses metadata and one disclosure with consent to give a refund. |
| `s009.suppression` | The outlook for sellers and campaigns excludes regions below the threshold. |
| `s010.certification` | The auditor calculates the chains again and identifies a change to one record. |

## Symbols and limits

Each flowchart has a maximum of 7 boxes, including group frames and other services.
Each sequence has a maximum of 7 lifelines, including actors.
The references identify components that share a box and parties that share a lifeline.
They also identify items that the diagrams do not show.

In a flowchart, solid lines and boxes show the functions in the code.
Dashed lines and boxes show functions in the design only.
In a sequence, a dotted arrow shows a reply.
The references identify steps that are only in the design.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.
