-- LICENSEURI https://yuruna.link/license
-- Copyright (c) 2026-2027 by Alisson Sol et al.
-- GUID: 429b8fe4-becd-4fb8-ad24-612236f78980
-- AmisAd POC database schema (skeleton): one PostgreSQL instance with one
-- schema for each stateful service (plan/design.md section 1).
-- fabric-coordinator is a stateless router and has none. Ledgers are
-- append-only, hash-chained tables (no blockchain). Each row has the sha256
-- of the previous row hash + its payload. Balances and views are derived and
-- not edited.

CREATE SCHEMA IF NOT EXISTS seller;
CREATE SCHEMA IF NOT EXISTS resource;
CREATE SCHEMA IF NOT EXISTS ads;
CREATE SCHEMA IF NOT EXISTS insights;
CREATE SCHEMA IF NOT EXISTS platform;
CREATE SCHEMA IF NOT EXISTS audit;
CREATE SCHEMA IF NOT EXISTS connect;
CREATE SCHEMA IF NOT EXISTS identity;
CREATE SCHEMA IF NOT EXISTS ledger;

-- Hash-chained ledger families (consent, settlement, attestation). The
-- payload is the CANONICAL service JSON as text, and hashes are sha256 hex
-- text: row_hash = sha256(prev_hash || payload). jsonb normalizes the key
-- order and thus breaks the chain verification on reload without a message.
-- IDs are text, because the match and environment IDs of the POC are sha256
-- hex digests and not uuids.
-- UNIQUE (prev_hash): only one row can use each head. Thus a fork (two
-- writers, or a retry after an ambiguous connection error) causes an insert
-- error and not an unverifiable chain without a message.
CREATE TABLE IF NOT EXISTS ledger.consent_ledger (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    grant_type  text        NOT NULL, -- participation | contribution | mandate | disclosure
    payload     text        NOT NULL, -- {subject, grant_type, action (grant|revoke|use), ts}. The subject is a pseudonymous hash. A use also has its match_id or scope
    prev_hash   text        NOT NULL UNIQUE,
    row_hash    text        NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS ledger.settlement_ledger (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    match_id    text        NOT NULL,
    entry_type  text        NOT NULL, -- split | adjustment
    payload     text        NOT NULL,
    prev_hash   text        NOT NULL UNIQUE,
    row_hash    text        NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS ledger.attestation_ledger (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    environment_id text        NOT NULL,
    lifecycle      text        NOT NULL, -- created | attested | executed | aborted | destroyed
    payload        text        NOT NULL,
    prev_hash      text        NOT NULL UNIQUE,
    row_hash       text        NOT NULL,
    created_at     timestamptz NOT NULL DEFAULT now()
);

-- Pending/confirmed settlement instructions (working state of ledger-svc).
-- settlement_ledger above is the immutable record of confirmed splits.
CREATE TABLE IF NOT EXISTS ledger.settlement_instructions (
    match_id    text PRIMARY KEY,
    value_cents bigint      NOT NULL CHECK (value_cents >= 0),
    splits      text        NOT NULL, -- canonical JSON [{party, amount_cents}]
    confirmed   boolean     NOT NULL DEFAULT false,
    created_at  timestamptz NOT NULL DEFAULT now()
);

-- Read-only role for audit-svc: independence is architectural.
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'amisad_audit_ro') THEN
        CREATE ROLE amisad_audit_ro NOLOGIN;
    END IF;
END
$$;
GRANT USAGE ON SCHEMA ledger TO amisad_audit_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA ledger TO amisad_audit_ro;

-- Seller tables for s001.fulfillment. See db/seed/s001.fulfillment.sql.
CREATE TABLE IF NOT EXISTS seller.offers (
    offer_id        text PRIMARY KEY,
    tenant          text        NOT NULL,
    title           text        NOT NULL,
    category        text        NOT NULL,
    region          text        NOT NULL,
    price_cents     bigint      NOT NULL CHECK (price_cents >= 0),
    deliver_by_days integer,
    auto_close      boolean     NOT NULL DEFAULT false,
    -- The full offer JSON as posted (canonical text). It contains the
    -- s002.fitting attributes and fitting_slots until they have relational
    -- tables.
    document        text        NOT NULL DEFAULT '{}',
    created_at      timestamptz NOT NULL DEFAULT now()
);

-- After an upgrade, add this table before you start seller-svc.
-- Store the inventory source version (delta_ts) with the stock.
-- After a restart, the service can then identify a previous version.
CREATE TABLE IF NOT EXISTS seller.inventory (
    offer_id text PRIMARY KEY REFERENCES seller.offers (offer_id),
    stock bigint NOT NULL CHECK (stock >= 0),
    delta_ts bigint NOT NULL CHECK (delta_ts >= 0)
);

-- Orders contain only the need context. There is no buyer identity column:
-- the schema is the privacy constraint.
CREATE TABLE IF NOT EXISTS seller.orders (
    match_id     text PRIMARY KEY,
    offer_id     text        NOT NULL REFERENCES seller.offers (offer_id),
    tenant       text        NOT NULL,
    need_context text        NOT NULL DEFAULT '',
    state        text        NOT NULL DEFAULT 'committed'
        CHECK (state IN ('committed', 'provisioning', 'fulfilled', 'settled')),
    -- In-person booking (s002.fitting): slot and appointment day, empty when none.
    slot_id      text        NOT NULL DEFAULT '',
    slot_day     text        NOT NULL DEFAULT '',
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now()
);

-- The edge resource service stores one allocation policy for each
-- jurisdiction. A jurisdiction without a policy can use all regions, thus a
-- policy that a restart loses removes the limit. resource-svc writes here
-- first and reloads at startup. regions is the canonical JSON array of the
-- permitted region names. Before you start resource-svc with DATABASE_URL on
-- an existing database, apply this additive migration.
CREATE TABLE IF NOT EXISTS resource.allocation_policies (
    jurisdiction text PRIMARY KEY,
    regions      text NOT NULL
);
