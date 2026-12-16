-- The bank's curated data layer (DATA_SPEC_V2.md). One PostgreSQL database per department, plus the pseudonym
-- vault, which only the load pipeline and approved workflows can read. Loaded from the raw source systems
-- (Finacle core banking, the card management system, the LOS, CMS and promotions APIs) by pipeline/curate.py.
--
--   vault               pseudonyms           CIF → R-xxxx, card number → K-xxxx, account → A-xxxx, FD → F-xxxx,
--                                            loan → L-xxxx, loan application → P-xxxx
--   cards_curated       card (CMS card master), product (CMS product API), merchant (alias reference),
--                       card_transaction (CMS postings)
--   marketing_curated   promotion, promotion_tier (promotions API), offer_history (written by the offer workflow)
--   core_curated        customer (Finacle CMG), account (GAM), account_transaction (HTD), fixed_deposit (TAM + ITC),
--                       standing_order (SIMT)
--   lending_curated     loan (LAM + LRS + ITC + COLMST + GAM), loan_repayment (LDT), loan_application (LOS API)
--
-- Tables are named after their key's stem (customer keyed by customer_ref, merchant by merchant_id), so a key field
-- in one department's table names the table it points at in another: the Context Engine's generated mappings
-- address a row by its table's name and a link by its field's stem, and the two meet.
--
-- Every curated table carries lineage (source_file or source_call, loaded_at). Most also carry content_hash (a row is
-- rewritten only when its content changes) and updated_at (moves only then). Nothing is pre-computed for the Choreo
-- Context Engine: no summaries, no aggregates. It reads the rows as they are, card_transaction included; the account
-- and loan transaction tables (account_transaction, loan_repayment) stay out of it.
--
-- Roles: curation_writer owns and writes every table; context_engine_ro reads the department databases
-- (SELECT + REPLICATION for change data capture), never the vault.
-- Run as a superuser:  psql -v writer_pw='...' -v engine_pw='...' -f schema.sql

CREATE ROLE curation_writer LOGIN PASSWORD :'writer_pw';
CREATE ROLE context_engine_ro LOGIN PASSWORD :'engine_pw' REPLICATION;

CREATE DATABASE vault OWNER curation_writer;
CREATE DATABASE cards_curated OWNER curation_writer;
CREATE DATABASE marketing_curated OWNER curation_writer;
CREATE DATABASE core_curated OWNER curation_writer;
CREATE DATABASE lending_curated OWNER curation_writer;
REVOKE CONNECT ON DATABASE vault FROM PUBLIC;

-- ============================================================ vault
\connect vault
SET ROLE curation_writer;
CREATE TABLE pseudonyms (
    kind        VARCHAR(16) NOT NULL,          -- customer | card | account | fixed_deposit | loan | loan_application
    real_value  VARCHAR(32) NOT NULL,          -- CIF, card number, account number, deposit number, loan number
    pseudonym   VARCHAR(16) NOT NULL UNIQUE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (kind, real_value)
);
RESET ROLE;

-- ============================================================ cards
\connect cards_curated
SET ROLE curation_writer;
CREATE TABLE load_log (
    id           BIGSERIAL PRIMARY KEY,
    source       VARCHAR(16) NOT NULL,         -- CMS.CARD, CMS.POST, CMS.PROD, REF.ALIAS ...
    source_file  VARCHAR(160) NOT NULL,        -- file name, or the API call
    content_sha  CHAR(64),                     -- the file's hash: a file is loaded once
    rows_in      INT,
    rows_loaded  INT,
    status       VARCHAR(12) NOT NULL,         -- LOADED | REJECTED
    report       TEXT,                         -- what the checks found
    loaded_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE card (                            -- CMS card master, one row per card_ref, replaced each night
    card_ref           VARCHAR(16) PRIMARY KEY,
    customer_ref       VARCHAR(16) NOT NULL,
    product_id         VARCHAR(20) NOT NULL,
    network            VARCHAR(16) NOT NULL,
    tier               VARCHAR(16) NOT NULL,
    card_type          VARCHAR(16) NOT NULL,
    status             VARCHAR(12) NOT NULL,   -- ACTIVE | BLOCKED | LOST | STOLEN
    opened_on          DATE NOT NULL,
    expiry_month       CHAR(7),                -- YYYY-MM
    credit_limit_band  VARCHAR(24) NOT NULL,
    utilisation_pct    NUMERIC(5,2),
    is_primary         BOOLEAN NOT NULL,
    snapshot_date      DATE NOT NULL,
    source_file        VARCHAR(160) NOT NULL,
    loaded_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash       CHAR(64) NOT NULL,
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE card_transaction (                -- CMS postings + merchant aliases, one row per transaction (sent to the Context Engine as is)
    txn_id             VARCHAR(32) PRIMARY KEY,
    card_ref           VARCHAR(16) NOT NULL,
    customer_ref       VARCHAR(16) NOT NULL,
    txn_datetime       TIMESTAMP NOT NULL,
    posted_date        DATE NOT NULL,
    amount_lkr         NUMERIC(14,2) NOT NULL,
    txn_type           VARCHAR(16) NOT NULL,   -- PURCHASE | REFUND | CASH_ADVANCE
    mcc                CHAR(4) NOT NULL,
    merchant_name_raw  VARCHAR(40) NOT NULL,   -- untrusted text, as the terminal sends it
    merchant_id        VARCHAR(32),            -- from the merchant aliases; NULL when unmapped
    terminal_city      VARCHAR(13),
    channel            VARCHAR(12) NOT NULL,   -- CONTACTLESS | POS | ECOM | MANUAL
    currency           CHAR(3),                -- a foreign-currency purchase's currency
    original_amount    NUMERIC(14,2),
    day_of_week        CHAR(3) NOT NULL,
    is_visit           BOOLEAN NOT NULL,
    source_file        VARCHAR(160) NOT NULL,
    loaded_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()   -- for the engine's connector (a posting never changes)
);
CREATE INDEX ON card_transaction (posted_date);
CREATE INDEX ON card_transaction (customer_ref, merchant_id);
CREATE TABLE product (                         -- CMS product API
    product_id              VARCHAR(20) PRIMARY KEY,
    name                    VARCHAR(64) NOT NULL,
    network                 VARCHAR(16) NOT NULL,
    tier                    VARCHAR(16) NOT NULL,
    card_type               VARCHAR(16) NOT NULL,
    annual_fee_lkr          NUMERIC(14,2) NOT NULL,
    min_monthly_income_lkr  NUMERIC(14,2) NOT NULL,
    active_from             DATE NOT NULL,
    active_to               DATE,
    source_call             VARCHAR(160) NOT NULL,
    loaded_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash            CHAR(64) NOT NULL,
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE merchant (                        -- merchant alias reference, one row per merchant with its approved aliases
    merchant_id   VARCHAR(32) PRIMARY KEY,
    brand         VARCHAR(64) NOT NULL,
    category      VARCHAR(32) NOT NULL,
    aliases       TEXT NOT NULL,               -- e.g. [FRESHLANE MARKET%; FLM*FRESHLANE%]
    approved_by   VARCHAR(64) NOT NULL,
    version       VARCHAR(16) NOT NULL,
    source_file   VARCHAR(160) NOT NULL,
    loaded_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash  CHAR(64) NOT NULL,
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
RESET ROLE;

-- ============================================================ marketing
\connect marketing_curated
SET ROLE curation_writer;
CREATE TABLE load_log (
    id BIGSERIAL PRIMARY KEY, source VARCHAR(16) NOT NULL, source_file VARCHAR(160) NOT NULL, content_sha CHAR(64),
    rows_in INT, rows_loaded INT, status VARCHAR(12) NOT NULL, report TEXT, loaded_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE promotion (                       -- promotions API
    promotion_id    VARCHAR(40) PRIMARY KEY,
    merchant_id     VARCHAR(32) NOT NULL,      -- the first of merchant_ids: the link to cards.merchant
    merchant_brand  VARCHAR(64) NOT NULL,
    merchant_ids    TEXT NOT NULL,             -- e.g. [M-FRESHLANE]
    mcc             CHAR(4),
    days_of_week    TEXT NOT NULL,             -- e.g. [SAT]
    valid_from      DATE NOT NULL,
    valid_to        DATE NOT NULL,
    channel         VARCHAR(12) NOT NULL,
    funded_by       VARCHAR(12) NOT NULL,
    terms_text      TEXT,                      -- untrusted text; also sent to the Context Engine as a document
    source_call     VARCHAR(160) NOT NULL,
    loaded_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash    CHAR(64) NOT NULL,
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE promotion_tier (                  -- promotions API tiers[], split: one row per tier
    tier_id                    VARCHAR(96) PRIMARY KEY,  -- promotion_id|network|tier|card_type
    promotion_id               VARCHAR(40) NOT NULL,
    network                    VARCHAR(16) NOT NULL,
    tier                       VARCHAR(16) NOT NULL,
    card_type                  VARCHAR(16) NOT NULL,
    discount_pct               NUMERIC(5,2),
    min_bill_lkr               NUMERIC(14,2),
    max_discount_per_bill_lkr  NUMERIC(14,2),
    source_call                VARCHAR(160) NOT NULL,
    loaded_at                  TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash               CHAR(64) NOT NULL,
    updated_at                 TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE offer_history (                   -- written by the customer offer workflow (born pseudonymised)
    offer_id       VARCHAR(32) PRIMARY KEY,
    run_id         VARCHAR(32) NOT NULL,
    customer_ref   VARCHAR(16) NOT NULL,
    promotion_id   VARCHAR(40) NOT NULL,
    offer_type     VARCHAR(24) NOT NULL,
    product_id     VARCHAR(20),
    channel        VARCHAR(12) NOT NULL,
    sent_at        TIMESTAMPTZ NOT NULL,
    outcome        VARCHAR(12) NOT NULL,       -- ACCEPTED | DECLINED | IGNORED | PENDING
    control_group  BOOLEAN NOT NULL DEFAULT false,
    loaded_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash   CHAR(64) NOT NULL,
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
RESET ROLE;

-- ============================================================ core banking
\connect core_curated
SET ROLE curation_writer;
CREATE TABLE load_log (
    id BIGSERIAL PRIMARY KEY, source VARCHAR(16) NOT NULL, source_file VARCHAR(160) NOT NULL, content_sha CHAR(64),
    rows_in INT, rows_loaded INT, status VARCHAR(12) NOT NULL, report TEXT, loaded_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE customer (                        -- Finacle CMG (name, NIC, phone, sex and date of birth are never stored)
    customer_ref    VARCHAR(16) PRIMARY KEY,
    segment         VARCHAR(24) NOT NULL,
    customer_since  DATE NOT NULL,
    age_band        VARCHAR(16),
    city            VARCHAR(64),
    income_band     VARCHAR(24),
    status          VARCHAR(12) NOT NULL,
    source_file     VARCHAR(160) NOT NULL,
    loaded_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash    CHAR(64) NOT NULL,
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE account (                         -- Finacle GAM, savings accounts
    account_ref   VARCHAR(16) PRIMARY KEY,
    customer_ref  VARCHAR(16) NOT NULL,
    account_type  VARCHAR(16) NOT NULL,
    currency      CHAR(3) NOT NULL,
    status        VARCHAR(12) NOT NULL,
    opened_on     DATE NOT NULL,
    balance_band  VARCHAR(24) NOT NULL,
    source_file   VARCHAR(160) NOT NULL,
    loaded_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash  CHAR(64) NOT NULL,
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE account_transaction (             -- Finacle HTD (not sent to the Context Engine; particulars dropped)
    txn_id        VARCHAR(32) PRIMARY KEY,     -- TRAN_ID-PART_TRAN_SRL_NUM
    account_ref   VARCHAR(16) NOT NULL,
    customer_ref  VARCHAR(16) NOT NULL,
    txn_datetime  TIMESTAMP NOT NULL,
    posted_date   DATE NOT NULL,
    amount_lkr    NUMERIC(14,2) NOT NULL,
    direction     VARCHAR(8) NOT NULL,         -- CREDIT | DEBIT
    channel       VARCHAR(24) NOT NULL,
    category      VARCHAR(24) NOT NULL,        -- derived from the channel and the particulars
    source_file   VARCHAR(160) NOT NULL,
    loaded_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ON account_transaction (posted_date);
CREATE TABLE fixed_deposit (                   -- Finacle TAM + ITC
    fixed_deposit_ref     VARCHAR(16) PRIMARY KEY,
    customer_ref          VARCHAR(16) NOT NULL,
    account_ref           VARCHAR(16),         -- the account it pays out to, when it does not renew
    principal_band        VARCHAR(24) NOT NULL,
    rate_pct              NUMERIC(5,2) NOT NULL,
    term_months           INT NOT NULL,
    start_date            DATE NOT NULL,
    maturity_date         DATE NOT NULL,
    maturity_instruction  VARCHAR(32) NOT NULL,   -- RENEW | CREDIT_TO_ACCOUNT
    source_file           VARCHAR(160) NOT NULL,
    loaded_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash          CHAR(64) NOT NULL,
    updated_at            TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE standing_order (                  -- Finacle SIMT (payee name dropped; payee_group keeps the meaning)
    standing_order_id  VARCHAR(32) PRIMARY KEY,
    account_ref        VARCHAR(16) NOT NULL,
    customer_ref       VARCHAR(16) NOT NULL,
    payee_group        VARCHAR(32) NOT NULL,
    amount_lkr         NUMERIC(14,2) NOT NULL,
    frequency          VARCHAR(12) NOT NULL,
    next_date          DATE NOT NULL,
    source_file        VARCHAR(160) NOT NULL,
    loaded_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash       CHAR(64) NOT NULL,
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);
RESET ROLE;

-- ============================================================ lending
\connect lending_curated
SET ROLE curation_writer;
CREATE TABLE load_log (
    id BIGSERIAL PRIMARY KEY, source VARCHAR(16) NOT NULL, source_file VARCHAR(160) NOT NULL, content_sha CHAR(64),
    rows_in INT, rows_loaded INT, status VARCHAR(12) NOT NULL, report TEXT, loaded_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE loan (                            -- Finacle LAM + LRS + ITC + COLMST + GAM; arrears derived from LDT
    loan_ref                VARCHAR(16) PRIMARY KEY,
    customer_ref            VARCHAR(16) NOT NULL,
    loan_product            VARCHAR(20) NOT NULL,   -- HL-FLOAT, PL-FIXED, ... (from the scheme code)
    product_type            VARCHAR(12) NOT NULL,   -- HOME | VEHICLE | PERSONAL | EDUCATION
    principal_band          VARCHAR(24) NOT NULL,
    outstanding_lkr         NUMERIC(14,2) NOT NULL,
    rate_pct                NUMERIC(5,2) NOT NULL,
    term_months             INT NOT NULL,
    start_date              DATE NOT NULL,
    maturity_date           DATE NOT NULL,
    remaining_months        INT NOT NULL,
    monthly_instalment_lkr  NUMERIC(14,2) NOT NULL,
    status                  VARCHAR(12) NOT NULL,   -- ACTIVE | IN_ARREARS | CLOSED
    days_past_due           INT NOT NULL,
    missed_payments_12m     INT NOT NULL,
    next_due_date           DATE,
    collateral              TEXT,
    snapshot_date           DATE NOT NULL,
    source_file             VARCHAR(160) NOT NULL,
    loaded_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash            CHAR(64) NOT NULL,
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE loan_repayment (                  -- Finacle LDT, one row per instalment demanded (not sent to the Context Engine)
    repayment_id  VARCHAR(32) PRIMARY KEY,
    loan_ref      VARCHAR(16) NOT NULL,
    customer_ref  VARCHAR(16) NOT NULL,
    due_date      DATE NOT NULL,
    paid_date     DATE,
    amount_lkr    NUMERIC(14,2) NOT NULL,
    status        VARCHAR(8) NOT NULL,         -- ON_TIME | LATE | MISSED (derived from the dates)
    days_late     INT NOT NULL,
    source_file   VARCHAR(160) NOT NULL,
    loaded_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ON loan_repayment (loan_ref, due_date);
CREATE TABLE loan_application (                -- LOS API (the decision reason is not kept)
    application_ref  VARCHAR(16) PRIMARY KEY,
    customer_ref     VARCHAR(16) NOT NULL,
    product_type     VARCHAR(12) NOT NULL,
    amount_band      VARCHAR(24) NOT NULL,
    purpose          TEXT,                     -- untrusted text
    applied_on       DATE NOT NULL,
    status           VARCHAR(12) NOT NULL,     -- SUBMITTED | IN_REVIEW | APPROVED | DECLINED
    channel          VARCHAR(16) NOT NULL,     -- BRANCH | MOBILE_APP | WEB
    source_file      VARCHAR(160) NOT NULL,
    loaded_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    content_hash     CHAR(64) NOT NULL,
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
RESET ROLE;

-- ============================================================ the Context Engine's reader (C1: no transactions)
\connect cards_curated
GRANT CONNECT ON DATABASE cards_curated TO context_engine_ro;
GRANT USAGE ON SCHEMA public TO context_engine_ro;
-- The graph gets a recent slice of the purchases (card_purchase: from 15 November, about 220 rows), kept in step with
-- card_transaction by a trigger; the full history stays with the Cards MCP server. Indexing every posting would take
-- hours on first start.
CREATE TABLE card_purchase (LIKE card_transaction INCLUDING DEFAULTS INCLUDING CONSTRAINTS);
ALTER TABLE card_purchase ADD PRIMARY KEY (txn_id);
ALTER TABLE card_purchase OWNER TO curation_writer;
CREATE FUNCTION copy_recent_purchase() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.posted_date >= DATE '2026-11-15' THEN
    INSERT INTO card_purchase SELECT NEW.* ON CONFLICT (txn_id) DO UPDATE SET
      amount_lkr = EXCLUDED.amount_lkr, merchant_id = EXCLUDED.merchant_id, is_visit = EXCLUDED.is_visit,
      updated_at = EXCLUDED.updated_at;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER card_purchase_copy AFTER INSERT OR UPDATE ON card_transaction FOR EACH ROW EXECUTE FUNCTION copy_recent_purchase();
GRANT SELECT ON card, product, merchant, card_transaction, card_purchase TO context_engine_ro;
CREATE PUBLICATION context_engine_pub FOR TABLE card, product, merchant, card_purchase;

\connect marketing_curated
GRANT CONNECT ON DATABASE marketing_curated TO context_engine_ro;
GRANT USAGE ON SCHEMA public TO context_engine_ro;
GRANT SELECT ON promotion, promotion_tier, offer_history TO context_engine_ro;
CREATE PUBLICATION context_engine_pub FOR TABLE promotion, promotion_tier, offer_history;

\connect core_curated
GRANT CONNECT ON DATABASE core_curated TO context_engine_ro;
GRANT USAGE ON SCHEMA public TO context_engine_ro;
GRANT SELECT ON customer, account, fixed_deposit, standing_order TO context_engine_ro;
CREATE PUBLICATION context_engine_pub FOR TABLE customer, account, fixed_deposit, standing_order;

\connect lending_curated
GRANT CONNECT ON DATABASE lending_curated TO context_engine_ro;
GRANT USAGE ON SCHEMA public TO context_engine_ro;
GRANT SELECT ON loan, loan_application TO context_engine_ro;
CREATE PUBLICATION context_engine_pub FOR TABLE loan, loan_application;
