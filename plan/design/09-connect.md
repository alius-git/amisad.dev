# AmisAd/connect — POC design

> connect-svc is the integration gateway -- versioned contracts, sandbox tenants, least-privilege workload credentials, and replayable event sync -- with no buyer-related surface in its contract, by construction.

See [../design.md](../design.md#9-diagrams) - [../applications.md](../applications.md#amisadconnect). Dashed = designed, not built. The registration and credentials box, the gateway and the ERP order replica are part of connect-svc (amisad-core). The first box contains the partner registration (sandbox until certified) and its workload credentials (for each tenant and capability).

```mermaid
flowchart TD
    contracts["Versioned contracts<br/>OpenAPI per service"]
    credentials["Registration + credentials<br/>sandbox - scoped grants"]
    gateway["Integration gateway<br/>refusals logged"]
    webhooks["ERP order replica<br/>monotonic - replayable - idempotent"]
    partner["External connector (Alex)<br/>ERP - inventory - POS"]
    identity["identity-mock<br/>workload identity"]
    seller["seller-svc<br/>offer catalog - inventory - orders"]

    partner -->|"register - certify first"| credentials
    partner -->|"offer catalog + inventory updates"| gateway
    gateway -->|"scope check per call"| credentials
    credentials -.->|"workload identity"| identity
    gateway -->|"offers, stock and inventory source version (delta_ts)"| seller
    seller -->|"every order state transition"| webhooks
    webhooks -->|"order lifecycle mirrored"| partner
    contracts -.-> partner
```

**POC notes**

- **The integration gateway** uses one credential for one tenant.
  The seller sets the scope of access to the offer catalog, inventory, and orders.
  The gateway examines the credential on each request.
  It rejects an unknown credential or one that the seller revoked.
  If the grant does not include the request, the gateway records the request and rejects it without data.

  For an offer catalog update, the gateway rejects a different tenant.
  For an inventory update, it sends the tenant from the grant and the inventory source version (`delta_ts`).
  The seller service makes sure that the offer and the grant have the same tenant.
  It accepts the same version again only if the stock is the same.
  It rejects a previous version.

  In the prototype, the credential is an opaque string.
  The plan for a subsequent version includes a workload JWT from `identity-mock`.
  The grant from the seller will limit access.
- **Sandbox-first is a promotion gate:** a partner registers with sandbox access only and certifies its connector against the same contracts before anything else is possible. Promotion to production-eligible belongs to the platform participant registry, which the POC does not have -- so sandbox and certification are tracked here.
- **Delivery is unordered and retried, and idempotent at the consumer:** each order transition mirrors to the ERP under a `(match_id, state)` key. The ERP order replica advances monotonically. Thus, a replayed or late-arriving delivery converges to the same order state with no duplicate effects and never regresses one (s007.inventory step 8). JetStream replaces the transport without changing that contract.
- **Revocation kills credentials, not data:** revoking the grant invalidates the credential at the integration gateway immediately. The catalog remains intact and hand-editable (s007.inventory step 9).
- **No buyer surface exists to leak:** the contract of this service contains no buyer identity, need content, or match detail fields. The privacy constraint is checked at the contract level (a CI rule over `poc/contracts/` on the growth path). The contracts today are the OpenAPI files under `poc/contracts/openapi/`. The event schemas under `poc/contracts/events/` are an empty skeleton until a scenario publishes on a subject.
- **The connector is played by the scenario,** driving these APIs as Elena's ERP would. A reference connector binary is optional, and real ERP adapters are Alex's product, not ours.

**Scenario coverage:** s007.inventory.

---

LICENSEURI https://yuruna.link/license

Copyright (c) 2026-2027 by Alisson Sol et al.

[Design](../design.md) | [Design overview](README.md)
