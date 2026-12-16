# Demo data v2: raw sources, curated layer, Context Engine

The bank's data in three layers, as a real bank has it:

1. **Raw sources**: what each source system delivers, in its own format and words (`data/raw/`,
   written by `raw_sources/generate_raw.py`). Nothing is masked here.
2. **Curated layer**: one PostgreSQL database per department (`cards_curated`, `marketing_curated`, `core_curated`,
   `lending_curated`), loaded by `pipeline/curate.py`. Codes are decoded, people and numbers are pseudonymised,
   merchants are matched, and every row gets a plain-language `summary`.
3. **Context Engine**: one source per department, registered **without a mapping**: the engine writes each table's
   mapping itself from its field names (ADR 0025). The connectors declare each table and its key. High-volume
   tables are **not** sent to the engine: `card_transaction`, `account_transaction`, `loan_repayment`.

The demo story (about 100 customers: their cards, card purchases, salaries, loans, FDs, standing orders) is
unchanged: it still comes from `bank/data_story.bal` and the stable values in `generate_raw.py`.

## 1. Raw sources

| System | What | Format | Path |
|---|---|---|---|
| Finacle (core banking) | customer, accounts, transactions, deposits, rates, standing instructions, loans | pipe-delimited table extracts | `raw/finacle/FIN_<TABLE>_<YYYYMMDD>.dat` |
| Card management system (CMS) | card master | pipe-delimited | `raw/cms/CMS_CARDMAST_<YYYYMMDD>.txt` |
| Card management system (CMS) | posted card transactions, one file per posting day | fixed-width | `raw/cms/CMS_POSTED_<YYYYMMDD>.txt` |
| CMS product API | card product catalogue | JSON | `raw/api/cms/v1/products.json` (`GET /cms/v1/products`) |
| Loan origination system (LOS) | loan applications | JSON | `raw/api/los/v1/applications.json` (`GET /los/v1/applications`) |
| Marketing platform | published promotions | JSON | `raw/api/marketing/v1/promotions.json` |
| CRM | consents (read live) | JSON | `raw/api/crm/v1/consents/<cif>.json` |
| Bank reference | merchant aliases | CSV | `raw/reference/merchant_aliases.csv` |

### Finacle extracts

Every extract is pipe-delimited, one record per line, the first field the record type:

```
H|<TABLE>|<BUSINESS_DATE DDMMYYYY>|FINACLE 10.2|<EXTRACT_RUN_ID>
C|<COLUMN>|<COLUMN>|...            column names, in order
D|<value>|<value>|...              one per row
T|<ROW_COUNT>|<HASH_TOTAL>         HASH_TOTAL = the sum of the extract's amount column, 2 decimals (0.00 if none)
```

Dates are `DD-MM-YYYY`, timestamps `DD-MM-YYYY HH24:MI:SS`, flags `Y`/`N`, amounts 2 decimals. Codes are
decoded with the reference code table `RCT`.

| Table | Rows | Columns |
|---|---|---|
| `RCT` reference codes | one per code | `REF_REC_TYPE` (CITY, SEGMENT, INCOME_SLAB, SCHEME, TRAN_RMKS, SI_PURPOSE, COLL_TYPE), `REF_CODE`, `REF_DESC` |
| `CMG` customer master general | one per customer (full extract) | `CIF_ID, CUST_TYPE, CUST_TITLE_CODE, CUST_NAME, CUST_DOB, CUST_SEX, NAT_ID_CARD_NUM, CUST_COMMU_PHONE_NUM_1, CUST_COMMU_CITY_CODE, CUST_OPN_DATE, SEGMENTATION_CLASS, CUST_INCOME_SLAB, CUST_STAT_CODE, DEL_FLG, LCHG_TIME` |
| `GAM` general account master | one per account: savings (`SBA`), term deposits (`TDA`), loans (`LAA`) | `ACID, FORACID, CIF_ID, SOL_ID, SCHM_TYPE, SCHM_CODE, ACCT_NAME, ACCT_CRNCY_CODE, ACCT_OPN_DATE, ACCT_CLS_FLG, CLR_BAL_AMT, FREZ_CODE, DEL_FLG, LAST_TRAN_DATE` |
| `HTD` history transaction detail | one file per transaction date, one row per part-transaction | `TRAN_DATE, TRAN_ID, PART_TRAN_SRL_NUM, ACID, PART_TRAN_TYPE (D/C), TRAN_AMT, TRAN_CRNCY_CODE, TRAN_TYPE, TRAN_SUB_TYPE, TRAN_PARTICULAR, TRAN_RMKS, VALUE_DATE, PSTD_DATE, PSTD_FLG, DEL_FLG` |
| `TAM` term deposit account master | one per FD | `ACID, DEPOSIT_AMOUNT, DEPOSIT_PERIOD_MTHS, OPEN_EFFECTIVE_DATE, MATURITY_DATE, MATURITY_AMOUNT, AUTO_RENEWAL_FLG, AUTO_CLOSURE_FLG, REPAYMENT_ACID, DEL_FLG` |
| `ITC` interest table code | one per FD or loan | `ENTITY_ID (ACID), INT_TBL_CODE, BASE_PCNT, PREF_PCNT, START_DATE` (rate = base + preferential) |
| `SIMT` standing instruction master | one per standing order | `SI_SRL_NUM, CIF_ID, DR_ACID, CR_ACCT_NAME, PURPOSE_CODE, AMOUNT, SI_FREQ_TYPE (M), NEXT_EXEC_DATE, DEL_FLG` |
| `LAM` loan account master | one per loan | `ACID, DIS_AMT, DIS_SHDL_DATE, REP_PERD_MTHS, EI_PERD_START_DATE, EI_PERD_END_DATE, DEL_FLG` |
| `LRS` loan repayment schedule | one per loan | `ACID, FLOW_ID (EIDEM), FLOW_START_DATE, LR_FREQ_TYPE (M), NUM_OF_FLOWS, FLOW_AMT` |
| `LDT` loan demand table | one per instalment demanded in the last 24 months | `ACID, SHDL_NUM, DMD_DATE, DMD_EFF_DATE, DMD_FLOW_ID, DMD_AMT, TOT_ADJ_AMT, LAST_ADJ_DATE, DEL_FLG` (paid when `TOT_ADJ_AMT = DMD_AMT`; unpaid: `TOT_ADJ_AMT = 0`, no date) |
| `COLMST` collateral master | one per loan with collateral | `COLL_ID, ACID, COLL_TYPE_CODE, COLL_DESC` |

Scheme codes (`GAM.SCHM_CODE`): `SB101` savings, `TD012` fixed deposit, `HL001` housing loan (floating), `PL002`
personal loan, `VL003` vehicle loan, `EL004` education loan. `TRAN_RMKS` carries the channel code: `SAL` salary
credit, `CEFT`, `SI` standing instruction, `CWD` cash withdrawal, `LQR` LankaQR.

### CMS card master (`CMS_CARDMAST_<YYYYMMDD>.txt`)

```
HDR|CMS|CARDMAST|<YYYYMMDD>
PAN|CIF_NO|CARD_PRODUCT|CARD_STATUS|EXPIRY_YYMM|ISSUE_DATE|CREDIT_LIMIT|OUTSTANDING_BAL|PRIMARY_SUPP
<rows>
TRL|<ROW_COUNT>|<SUM CREDIT_LIMIT>
```

`CARD_PRODUCT` is the CMS's internal code (`VCL1` Nova Classic, `VGD1` Nova Gold, `VPT1` Nova Platinum, `VIN1`
Nova Infinite, `MGD1` Orbit Gold, `MPT1` Orbit Platinum), decoded by the product API. `CARD_STATUS`:
`00` normal, `05` blocked, `41` lost, `43` stolen. Amounts in **cents** (minor units). Dates `YYYYMMDD`.
`PRIMARY_SUPP` `P`/`S`.

### CMS posted transactions (`CMS_POSTED_<YYYYMMDD>.txt`), fixed width

`HDR` + posting date in the first record, `TRL` + row count (8) + bill-amount total in cents (15) in the last.
Detail records (`01`), 1-based character positions:

| Pos | Len | Field | |
|---|---|---|---|
| 1 | 2 | `REC_TYPE` | `01` |
| 3 | 16 | `PAN` | |
| 19 | 8 | `TXN_DATE` | `YYYYMMDD` |
| 27 | 6 | `TXN_TIME` | `HHMMSS` |
| 33 | 8 | `POST_DATE` | `YYYYMMDD` |
| 41 | 2 | `TXN_CODE` | `05` purchase, `06` refund, `07` cash advance |
| 43 | 12 | `BILL_AMT` | cents, zero-padded |
| 55 | 3 | `BILL_CCY` | ISO numeric, `144` = LKR |
| 58 | 12 | `TXN_AMT` | cents |
| 70 | 3 | `TXN_CCY` | |
| 73 | 4 | `MCC` | |
| 77 | 25 | `MERCHANT_NAME` | DE43 name, upper case, space-padded (truncated) |
| 102 | 13 | `MERCHANT_CITY` | DE43 city, space-padded |
| 115 | 2 | `COUNTRY` | `LK` |
| 117 | 8 | `TERMINAL_ID` | |
| 125 | 6 | `AUTH_CODE` | |
| 131 | 2 | `POS_ENTRY_MODE` | `07` contactless, `05` chip, `81` e-commerce |
| 133 | 12 | `TXN_REF` | the transaction's reference (unique) |

### APIs

- `GET /cms/v1/products` → `{"products": [{"productCode", "cmsProductCode", "name", "network", "tier", "cardType",
  "annualFee": {"amount", "currency"}, "minMonthlyIncome": {"amount", "currency"}, "activeFrom", "activeTo"}]}`
- `GET /los/v1/applications` → `{"applications": [{"applicationNumber", "cifId", "productType", "requestedAmount":
  {"amount", "currency"}, "purpose", "applicationDate", "stage" (SUBMITTED | CREDIT_REVIEW | REJECTED | APPROVED),
  "channelCode" (BRN | MAPP | WEB), "decision": {"date", "reason"} | null}]}`
- `GET /marketing/v1/promotions`, `GET /crm/v1/consents/{cif}`: unchanged from v1.

## 2. Curated layer

Tables are **named after their key's stem** (`customer` keyed by `customer_ref`, `merchant` by `merchant_id`), so
a key field in one department's table names the table it points at in another; the Context Engine addresses a
row by its table's name and a link by its field's stem, and the two meet. Every row carries `summary` (one plain
sentence or two), `source_file` or `source_call`, `loaded_at`, `content_hash`, `updated_at`, except the
high-volume tables, which carry `source_file` and `loaded_at` only.

Pseudonyms (from the vault): customer `R-XXXX`, card `K-XXXX`, account `A-XXXX`, fixed deposit `F-XXXX`, loan
`L-XXXX`, loan application `P-XXXX`. Names, NICs, phone numbers, full card and account numbers are never stored.

### cards_curated

| Table | Key | Columns | To the engine |
|---|---|---|---|
| `card` | `card_ref` | `customer_ref, product_id, network, tier, card_type, status, opened_on, expiry_month, credit_limit_band, utilisation_pct, is_primary, snapshot_date, summary` | yes |
| `product` | `product_id` | `name, network, tier, card_type, annual_fee_lkr, min_monthly_income_lkr, active_from, active_to, summary` | yes |
| `merchant` | `merchant_id` | `brand, category, aliases, approved_by, version, summary` | yes |
| `customer_merchant_month` | `feature_id` | `customer_ref, merchant_id, month, visits, visit_days, sat_visits, sun_visits, weekday_visits, spend_lkr, median_bill_lkr, max_bill_lkr, cards_used, primary_card_tier, summary` | yes |
| `portfolio_stat` | `stat_id` | `summary` | yes |
| `card_transaction` | `txn_id` | `card_ref, customer_ref, txn_datetime, posted_date, amount_lkr, txn_type, mcc, merchant_name_raw, merchant_id, terminal_city, channel, currency, original_amount, day_of_week, is_visit` | **no** |

### marketing_curated

| Table | Key | Columns | To the engine |
|---|---|---|---|
| `promotion` | `promotion_id` | `merchant_id, merchant_brand, merchant_ids, mcc, days_of_week, valid_from, valid_to, channel, funded_by, terms_text, summary` | yes |
| `promotion_tier` | `tier_id` | `promotion_id, network, tier, card_type, discount_pct, min_bill_lkr, max_discount_per_bill_lkr, summary` | yes |
| `offer_history` | `offer_id` | `run_id, customer_ref, promotion_id, offer_type, product_id, channel, sent_at, outcome, control_group, summary` | yes |

### core_curated

| Table | Key | Columns | To the engine |
|---|---|---|---|
| `customer` | `customer_ref` | `segment, customer_since, age_band, city, income_band, status, summary` | yes |
| `account` | `account_ref` | `customer_ref, account_type, currency, status, opened_on, balance_band, summary` | yes |
| `fixed_deposit` | `fixed_deposit_ref` | `customer_ref, account_ref, principal_band, rate_pct, term_months, start_date, maturity_date, maturity_instruction, summary` | yes |
| `standing_order` | `standing_order_id` | `account_ref, customer_ref, payee_group, amount_lkr, frequency, next_date, summary` | yes |
| `account_transaction` | `txn_id` | `account_ref, customer_ref, txn_datetime, posted_date, amount_lkr, direction, channel, category` | **no** |

### lending_curated

| Table | Key | Columns | To the engine |
|---|---|---|---|
| `loan` | `loan_ref` | `customer_ref, loan_product, product_type, principal_band, outstanding_lkr, rate_pct, term_months, start_date, maturity_date, remaining_months, monthly_instalment_lkr, status, days_past_due, missed_payments_12m, next_due_date, collateral, snapshot_date, summary` | yes |
| `loan_application` | `application_ref` | `customer_ref, product_type, amount_band, purpose, applied_on, status, channel, summary` | yes |
| `loan_repayment` | `repayment_id` | `loan_ref, customer_ref, due_date, paid_date, amount_lkr, status, days_late` | **no** |

Value sets keep v1's: segment `MASS | MASS_AFFLUENT | AFFLUENT | PRIVATE`; income band `LKR_100K_300K | LKR_300K_500K |
LKR_500K_1M | LKR_1M_PLUS`; loan `status` `ACTIVE | IN_ARREARS | CLOSED`; repayment `status` `ON_TIME | LATE | MISSED`;
card `status` `ACTIVE | BLOCKED | LOST | STOLEN`; loan application `status` `SUBMITTED | IN_REVIEW | APPROVED | DECLINED`,
`channel` `BRANCH | MOBILE_APP | WEB`.

## 3. Context Engine

- Sources `cards-curated`, `marketing-curated`, `core-curated`, `lending-curated`: type `postgresql`, **no
  `structuredMapping`**, audience `src:<dept>` → group `card-agents`.
- Each department's database integration (`integrations/ballerina/database.postgresql`) lists the tables marked
  "to the engine" above, with `primaryKey` = the table's key and `columns` = its other columns; it declares them to
  the engine (`PUT /v1/sources/{id}/schema`) and streams their changes.
- Documents (promotion terms, product terms, offer policy, data ownership) stay a `file` source, unchanged.
