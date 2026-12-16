# The bank's data: raw sources → curated layer → MCP servers and Context Engine

The bank's data in three layers, as a real bank has it. Everything is synthetic (see [../DATA.md](../DATA.md)).
Field-level formats and table columns: [DATA_SPEC_V2.md](DATA_SPEC_V2.md).

```
raw/  what the source systems deliver          pipeline/curate.py                  curated-db (PostgreSQL)        read by
───────────────────────────────────────        ──────────────────────────          ──────────────────────         ─────────────────────────
finacle/  core banking extracts (.dat)  ──┐    check each file's trailer           core_curated      ─┐         mcp/  department MCP servers
cms/      card master + daily posted    │     decode codes (RCT)                   cards_curated      ├─────▶   (the agent's exact data)
          card transactions (.txt)      ├───▶ pseudonymise (vault)       ───────▶  marketing_curated  │
api/      CMS products, LOS, marketing  │     band amounts, drop free text         lending_curated   ─┘──CDC─▶ Choreo Context Engine
          promotions, CRM consent (JSON)│     match merchants                                                    (its knowledge graph)
reference/ merchant aliases (.csv)     ──┘    write only what changed                                  documents ─▶ (terms, policy, ownership)
```

## Folders

| Folder | What | Made or used by |
|---|---|---|
| `raw/finacle/` | Core banking extracts in Finacle's format: `FIN_CMG` customers, `FIN_GAM` accounts, `FIN_HTD` account transactions (one file per day), `FIN_TAM` fixed deposits, `FIN_SIMT` standing orders, `FIN_LAM`/`FIN_LDT`/`FIN_LRS` loans, instalments and repayment schedules, `FIN_COLMST` collateral, `FIN_ITC` interest rates, `FIN_RCT` reference codes. Pipe-delimited, with a header (`H`), column (`C`), data (`D`) and trailer (`T`: row count, hash total) record. | `raw_sources/generate_raw.py` |
| `raw/cms/` | The card management system: `CMS_CARDMAST` (every card, pipe-delimited) and `CMS_POSTED_<date>` (posted card transactions, fixed width: each field at set character positions, numbers zero-padded, text space-padded). | `generate_raw.py` |
| `raw/api/` | The source systems that answer over REST: `cms/v1/products.json` (card catalogue), `los/v1/applications.json` (loan applications), `marketing/v1/promotions.json` (promotions and tiers), `crm/v1/consents/<cif>.json` (marketing consent, one per customer). | `generate_raw.py`; served by `raw_sources/raw_api.py` |
| `raw/reference/` | `merchant_aliases.csv`: the raw merchant names on card statements ("POS 6663 FRESHLANE MKT MA") → one merchant. | `generate_raw.py` |
| `raw_sources/` | `generate_raw.py` writes `raw/`; `raw_api.py` serves the source systems' APIs on port 8096 (promotions published in the demo come from the mock bank, `GET /promotions/notices`). | the `pipeline` container |
| `pipeline/` | `curate.py`: raw → curated, one `load_*` function per source, every 30 s and on `POST /curate`. `data_api.py`: the Core banking and Lending dashboards' numbers and the bank-event feed (`/overview/*`, `/events`). `vault_seed.csv`: the pseudonym vault's seed. | `pipeline` and `data-api` containers |
| `db/` | `schema.sql` (the four curated databases), `init.sh` (databases, roles), `mcp_views.sql` (what the MCP servers may read), `card_offer_agent_role.sql` (read-only role). | `curated-db` container |
| `mcp/` | `bank_mcp_server.py`: one MCP server per department (`/cards-mcp`, `/marketing-mcp`, `/core-banking-mcp`, `/lending-mcp`) over the curated data; `specs/` their tool definitions. | `mcp` container (port 8098) |
| `context_engine/` | `documents/c2` (promotion terms, product terms, the card offer policy) and `documents/c3` (data ownership), made by `make_documents.py` and loaded into the Context Engine as documents. `rml/` is from the first version (mappings written by hand) and is not used: the engine now maps the curated tables itself. | `engine-sync` container (`deploy/setup/sync.py`) |

## Raw → curated

`curate.py` loads each source the way a bank's ingestion would:

- **Checks**: every file's trailer (row count and amount total) must match its rows, else the whole file is
  rejected and the last good data kept. Each file is loaded once (its hash is recorded in `load_log`).
- **Pseudonyms** from the vault: customer `R-XXXX`, card `K-XXXX`, account `A-XXXX`, fixed deposit `F-XXXX`,
  loan `L-XXXX`, application `P-XXXX`. The mock bank keeps the same mapping, so the workflow can turn the agent's
  pseudonym back into a customer.
- **Masking**: names, NIC and phone numbers, full card and account numbers, payee names and transaction narratives
  are dropped; credit limits, balances, principals and ages are banded.
- **Derived**: codes decoded (Finacle's reference codes, the CMS's product codes), `merchant_id` from the aliases,
  `day_of_week`, `is_visit`, a transaction `category`, and a plain-language `summary` on every row the Context
  Engine reads.
- **Not stored**: CRM consent. The offer workflow reads it live from `GET /crm/v1/consents/{cif}` before contacting
  a customer.

| Database | Tables |
|---|---|
| `core_curated` | `customer`, `account`, `account_transaction`, `fixed_deposit`, `standing_order` |
| `cards_curated` | `card`, `product`, `merchant`, `card_transaction`, `customer_merchant_month`, `portfolio_stat` |
| `marketing_curated` | `promotion`, `promotion_tier`, `offer_history` (written by the offer workflow) |
| `lending_curated` | `loan`, `loan_repayment`, `loan_application` |

## Curated → the agent

- **Department MCP servers** (`mcp/`): each department's catalogue and read-only SQL over its own tables. The
  agent uses them for every list and number (who shops at FreshLane on Saturdays, what each saves).
- **Choreo Context Engine**: one source per department database, streamed by the change-feed connectors
  (`cdc-cards`, `cdc-core`, `cdc-lending`, `cdc-marketing`), plus the documents. The agent uses it for the picture:
  the promotion, its terms, the offer policy. High-volume tables (`card_transaction`, `account_transaction`,
  `loan_repayment`) are not sent to the engine.

## Run it

`./run.sh` at the top of the repository runs all of it in Docker. On its own, the load is
`docker compose exec pipeline sh -c 'cd data/pipeline && python3 curate.py once'`; regenerate the raw files with
`python3 data/raw_sources/generate_raw.py`.
