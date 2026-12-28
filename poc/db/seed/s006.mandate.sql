-- LICENSEURI https://yuruna.link/license
-- Copyright (c) 2026-2027 by Alisson Sol et al.
-- GUID: 425329c5-e04e-422b-9003-a76a3f9c448b
-- AmisAd POC - s006.mandate seed: Delegated Procurement Under a Scoped
-- Mandate.
-- NOTE: the live sequence seeds via the APIs. The mandate grant/revoke is a
-- hash-chained consent-ledger append (grant_type 'mandate', pseudonymous
-- principal + delegate subjects) that cannot be seeded with plain INSERTs;
-- the coordinator's delegate state is in-memory. Only Elena's offers are
-- relational (a staple within the per-item limit, a premium item above it):

INSERT INTO seller.offers
    (offer_id, tenant, title, category, region, price_cents, deliver_by_days, auto_close)
VALUES
    ('serving-set-01', 'elena-atelier', 'Ceramic serving set', 'housewares',
     'region-a', 11000, 10, false),
    ('premium-vase-06', 'elena-atelier', 'Premium crystal vase', 'housewares',
     'region-a', 18000, 10, false)
ON CONFLICT (offer_id) DO NOTHING;
