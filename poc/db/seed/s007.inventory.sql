-- LICENSEURI https://yuruna.link/license
-- Copyright (c) 2026-2027 by Alisson Sol et al.
-- GUID: 42361ec0-1f9a-40c2-94ab-86940b7925da
-- AmisAd POC - s007.inventory seed: Enterprise Integration Onboarding and
-- Inventory-Truth Matching.
-- NOTE: the live sequence seeds through the connector APIs. connect-svc keeps
-- partners, scoped credentials, inventory deltas, the ERP order replica and
-- the audit log in memory. The gateway synchronizes the catalog to
-- seller-svc. This is the equivalent relational catalog. The external sale
-- sets erp-lamp-01 to zero, and erp-clock-02 is the in-stock alternative:

INSERT INTO seller.offers
    (offer_id, tenant, title, category, region, price_cents, deliver_by_days, auto_close)
VALUES
    ('erp-lamp-01', 'elena-atelier', 'ERP table lamp', 'housewares',
     'region-a', 8000, 5, true),
    ('erp-clock-02', 'elena-atelier', 'ERP wall clock', 'housewares',
     'region-a', 9000, 5, true)
ON CONFLICT (offer_id) DO NOTHING;
