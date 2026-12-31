-- LICENSEURI https://yuruna.link/license
-- Copyright (c) 2026-2027 by Alisson Sol et al.
-- GUID: 42e64b98-a616-46d3-9c91-7b0e4d1132a3
-- AmisAd POC - s003.silence seed: Consent Revocation and the Right to Silence.
-- NOTE: the live sequence seeds through the APIs, which write through to
-- PostgreSQL. Consent entries are hash-chained rows (prev_hash/row_hash), and
-- plain INSERTs cannot calculate the chain. Thus grants, revocations and new
-- grants go through ledger-svc POST /v1/consents (through the coordinator,
-- which derives the pseudonymous subject). This file shows only the
-- relational side: the catalog at the start of the scenario. The comment at
-- the end gives the offer that brisa-outlet publishes during the pause.

INSERT INTO seller.offers
    (offer_id, tenant, title, category, region, price_cents, deliver_by_days, auto_close)
VALUES
    ('serving-set-01', 'elena-atelier', 'Ceramic serving set', 'housewares',
     'region-a', 11000, 10, true),
    ('crystal-vase-02', 'elena-atelier', 'Crystal vase', 'housewares',
     'region-a', 15000, 5, true)
ON CONFLICT (offer_id) DO NOTHING;

-- The offer 'linen-wrap-09' of brisa-outlet (dresses, region-a, 13000,
-- deliver 2, auto_close, attributes midi/sleeves/warm-fabric) is NOT part of
-- the start state. The scenario publishes it DURING the pause. If the seed
-- contains it, it matches the open dress need at submit time, and the
-- scenario does not test the pause.
