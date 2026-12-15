-- The Card offer agent's read-only role: every curated department table, transactions included (they are
-- pseudonymised here), so the agent can count and filter exactly. It never gets the vault, the only place
-- real identities live. Run as a superuser:  psql -v agent_pw='...' -f card_offer_agent_role.sql
-- New tables are covered by the default privileges below, so a new department only needs CONNECT and USAGE.
SELECT 'CREATE ROLE card_offer_agent_ro LOGIN PASSWORD ' || quote_literal(:'agent_pw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'card_offer_agent_ro') \gexec
ALTER ROLE card_offer_agent_ro SET default_transaction_read_only = on;
ALTER ROLE card_offer_agent_ro SET statement_timeout = '10s';

\connect cards_curated
GRANT CONNECT ON DATABASE cards_curated TO card_offer_agent_ro;
GRANT USAGE ON SCHEMA public TO card_offer_agent_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO card_offer_agent_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE curation_writer IN SCHEMA public GRANT SELECT ON TABLES TO card_offer_agent_ro;

\connect marketing_curated
GRANT CONNECT ON DATABASE marketing_curated TO card_offer_agent_ro;
GRANT USAGE ON SCHEMA public TO card_offer_agent_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO card_offer_agent_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE curation_writer IN SCHEMA public GRANT SELECT ON TABLES TO card_offer_agent_ro;

\connect core_curated
GRANT CONNECT ON DATABASE core_curated TO card_offer_agent_ro;
GRANT USAGE ON SCHEMA public TO card_offer_agent_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO card_offer_agent_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE curation_writer IN SCHEMA public GRANT SELECT ON TABLES TO card_offer_agent_ro;

\connect lending_curated
GRANT CONNECT ON DATABASE lending_curated TO card_offer_agent_ro;
GRANT USAGE ON SCHEMA public TO card_offer_agent_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO card_offer_agent_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE curation_writer IN SCHEMA public GRANT SELECT ON TABLES TO card_offer_agent_ro;
