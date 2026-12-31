-- LICENSEURI https://yuruna.link/license
-- Copyright (c) 2026-2027 by Alisson Sol et al.
-- GUID: 42b1b810-dec7-4693-8e85-3d3fbdda0298
-- AmisAd POC - s002.fitting seed: Elena's dress catalog (one dusty blue), a
-- second seller's out-of-range/past-deadline dresses, and fitting slots.
-- NOTE: the live sequence seeds through the seller-svc API, which writes
-- through to PostgreSQL. The persisted offer document
-- (seller.offers.document) contains the attributes and fitting slots. They
-- become relational when the schema has offer_attributes/fitting_slots
-- tables.

INSERT INTO seller.offers
    (offer_id, tenant, title, category, region, price_cents, deliver_by_days, auto_close)
VALUES
    -- Qualifying: midi + sleeves + warm fabric, Thursday slot (thu-1).
    ('linen-midi-04', 'elena-atelier', 'Linen midi dress', 'dresses',
     'region-a', 18000, 3, false),
    -- Excluded color. This dress costs less than the qualifying dress, thus
    -- only the exclusion and not the price can keep it off the shortlist.
    ('dusty-blue-02', 'elena-atelier', 'Dusty blue midi dress', 'dresses',
     'region-a', 16000, 3, false),
    -- Missing required attributes (sleeveless, no warm fabric).
    ('silk-slip-03', 'elena-atelier', 'Silk slip dress', 'dresses',
     'region-a', 15000, 3, false),
    -- Second seller: past the deadline, and out of range.
    ('wool-midi-07', 'brisa-outlet', 'Wool midi dress', 'dresses',
     'region-a', 14000, 30, false),
    ('linen-wrap-08', 'brisa-outlet', 'Linen wrap dress', 'dresses',
     'region-b', 13000, 2, false)
ON CONFLICT (offer_id) DO NOTHING;

-- Maya's participation consent is a hash-chained ledger append. Plain INSERTs
-- cannot seed chained rows, thus ledger-svc seeds the consent.
