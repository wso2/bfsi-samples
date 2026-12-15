-- The department schemas the Bank MCP servers (data/mcp) query: in each department database, a schema
-- named after the department (cards, marketing, core, lending, as the MCP specs in bank_mcp/ call them) holding
-- VIEWS over the curated public tables with business columns only. Lineage and change-tracking columns
-- (source_file, source_call, loaded_at, content_hash, updated_at) and the load_log table are left out.
-- The MCP server runs every query as card_offer_agent_ro with search_path set to the department schema, so both
-- cards.card_transaction and card_transaction work.
-- Idempotent (CREATE OR REPLACE). Run as a superuser after schema.sql and card_offer_agent_role.sql:
--   docker compose exec -T curated-db psql -U postgres -v ON_ERROR_STOP=1 -f - < db/mcp_views.sql

-- ============================================================ cards
\connect cards_curated
CREATE SCHEMA IF NOT EXISTS cards;
CREATE OR REPLACE VIEW cards.card AS
    SELECT card_ref, customer_ref, product_id, network, tier, card_type, status, opened_on, expiry_month,
           credit_limit_band, utilisation_pct, is_primary, snapshot_date
    FROM public.card;
CREATE OR REPLACE VIEW cards.card_transaction AS
    SELECT txn_id, card_ref, customer_ref, txn_datetime, posted_date, amount_lkr, txn_type, mcc, merchant_name_raw,
           merchant_id, terminal_city, channel, currency, original_amount, day_of_week, is_visit
    FROM public.card_transaction;
CREATE OR REPLACE VIEW cards.product AS
    SELECT product_id, name, network, tier, card_type, annual_fee_lkr, min_monthly_income_lkr, active_from,
           active_to
    FROM public.product;
CREATE OR REPLACE VIEW cards.merchant AS
    SELECT merchant_id, brand, category, aliases, approved_by, version
    FROM public.merchant;
GRANT USAGE ON SCHEMA cards TO card_offer_agent_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA cards TO card_offer_agent_ro;

-- ============================================================ marketing
\connect marketing_curated
CREATE SCHEMA IF NOT EXISTS marketing;
CREATE OR REPLACE VIEW marketing.promotion AS
    SELECT promotion_id, merchant_brand, merchant_ids, merchant_id, mcc, days_of_week, valid_from, valid_to, channel,
           funded_by, terms_text
    FROM public.promotion;
CREATE OR REPLACE VIEW marketing.promotion_tier AS
    SELECT tier_id, promotion_id, network, tier, card_type, discount_pct, min_bill_lkr, max_discount_per_bill_lkr
    FROM public.promotion_tier;
CREATE OR REPLACE VIEW marketing.offer_history AS
    SELECT offer_id, run_id, customer_ref, promotion_id, offer_type, product_id, channel, sent_at, outcome,
           control_group
    FROM public.offer_history;
GRANT USAGE ON SCHEMA marketing TO card_offer_agent_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA marketing TO card_offer_agent_ro;

-- ============================================================ core banking
\connect core_curated
CREATE SCHEMA IF NOT EXISTS core;
CREATE OR REPLACE VIEW core.customer AS
    SELECT customer_ref, segment, customer_since, age_band, city, income_band, status
    FROM public.customer;
CREATE OR REPLACE VIEW core.account AS
    SELECT account_ref, customer_ref, account_type, currency, status, opened_on, balance_band
    FROM public.account;
CREATE OR REPLACE VIEW core.account_transaction AS
    SELECT txn_id, account_ref, customer_ref, txn_datetime, posted_date, amount_lkr, direction, channel, category
    FROM public.account_transaction;
CREATE OR REPLACE VIEW core.fixed_deposit AS
    SELECT fixed_deposit_ref, customer_ref, account_ref, principal_band, rate_pct, term_months, start_date,
           maturity_date, maturity_instruction
    FROM public.fixed_deposit;
CREATE OR REPLACE VIEW core.standing_order AS
    SELECT standing_order_id, account_ref, customer_ref, payee_group, amount_lkr, frequency, next_date
    FROM public.standing_order;
GRANT USAGE ON SCHEMA core TO card_offer_agent_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA core TO card_offer_agent_ro;

-- ============================================================ lending
\connect lending_curated
CREATE SCHEMA IF NOT EXISTS lending;
CREATE OR REPLACE VIEW lending.loan AS
    SELECT loan_ref, customer_ref, loan_product, product_type, principal_band, outstanding_lkr, rate_pct, term_months,
           start_date, maturity_date, remaining_months, monthly_instalment_lkr, status, days_past_due,
           missed_payments_12m, next_due_date, collateral, snapshot_date
    FROM public.loan;
CREATE OR REPLACE VIEW lending.loan_repayment AS
    SELECT repayment_id, loan_ref, customer_ref, due_date, paid_date, amount_lkr, status, days_late
    FROM public.loan_repayment;
CREATE OR REPLACE VIEW lending.loan_application AS
    SELECT application_ref, customer_ref, product_type, amount_band, purpose, applied_on, status, channel
    FROM public.loan_application;
GRANT USAGE ON SCHEMA lending TO card_offer_agent_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA lending TO card_offer_agent_ro;
