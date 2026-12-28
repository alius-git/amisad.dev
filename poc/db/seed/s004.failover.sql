-- LICENSEURI https://yuruna.link/license
-- Copyright (c) 2026-2027 by Alisson Sol et al.
-- GUID: 42be5ebc-8038-4878-a9ef-c06cebc41f38
-- AmisAd POC - s004.failover seed: Sovereign Slice Allocation, Isolation
-- Fault, and Attested Failover.
-- NOTE: the live sequence uses the APIs to make the state of the scenario.
-- resource-svc keeps the edges and their capacity in memory. It writes the
-- allocation policy to resource.allocation_policies. slice-runtime keeps the
-- faults. The attestation rows for the lifecycles have a hash chain, which an
-- INSERT statement with constant values cannot make. Thus, this file contains
-- only the catalog:

INSERT INTO seller.offers
    (offer_id, tenant, title, category, region, price_cents, deliver_by_days, auto_close)
VALUES
    ('serving-set-01', 'elena-atelier', 'Ceramic serving set', 'housewares',
     'region-a', 11000, 10, true)
ON CONFLICT (offer_id) DO NOTHING;
