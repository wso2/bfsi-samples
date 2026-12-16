#!/usr/bin/env python3
"""The curated layer's read-only data API, for the Card offer agent and the bank-event feed.

    GET  /health
    GET  /catalog          every department's curated tables and columns, with what each table means
    POST /query            {"department": "cards", "sql": "SELECT ..."}: one read-only SELECT, at most 200 rows
    GET  /overview/core    the Core banking dashboard's numbers and lists (deposits, segments, its events)
    GET  /overview/lending the Lending dashboard's (loan book, arrears, applications, its events)
    GET  /events           bank events detected in the curated data now (fixed deposits maturing, loans in
                           arrears, repayments to other lenders, building-material spending, ...)

It connects as card_offer_agent_ro (db/card_offer_agent_role.sql): SELECT on every curated department table,
transactions included (they hold pseudonyms only), and nothing on the vault. The role's transactions are
read-only and time out after 10 s, so a bad query cannot change or stall anything.

    PGPASSWORD=<card_offer_agent_ro password> uv run --with 'psycopg[binary]' python3 data_api.py   (DATA_API_PORT 8097)
"""
import datetime as dt
import decimal
import json
import os
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import psycopg

DEPARTMENTS = {"cards": "cards_curated", "marketing": "marketing_curated", "core": "core_curated", "lending": "lending_curated"}
DEPT_NAMES = {"cards": "Cards", "marketing": "Marketing", "core": "Core banking", "lending": "Lending"}
MAX_ROWS = 200

# What each table means, so the agent reads the columns right. Columns themselves are read live.
TABLE_NOTES = {
    "card": "One active card per row; network NOVA|ORBIT, tier low to high CLASSIC, GOLD, PLATINUM, INFINITE; "
             "utilisation_pct = balance as a % of the limit.",
    "product": "The card catalog. Use the exact name when naming a card.",
    "merchant": "One row per merchant with its category and the statement spellings (aliases) that map to it.",
    "card_transaction": "Every card purchase, about 8 weeks. merchant_id is already resolved from the messy statement "
                         "string; is_visit is true for purchases (not refunds); day_of_week MON..SUN.",
    "promotion": "Card promotions as published (merchant, days_of_week, valid_from/valid_to, terms_text).",
    "promotion_tier": "One row per card a promotion accepts (network, tier, card_type) with its discount, minimum bill and cap.",
    "offer_history": "Offers sent to customers and their outcome (learning loop).",
    "customer": "Profile per customer: segment, customer_since, age_band, city, income_band.",
    "account": "Current and savings accounts; balance_band instead of the exact balance.",
    "account_transaction": "Current-account movements, 24 months. category: SALARY, LOAN_REPAYMENT, LEASE_REPAYMENT, "
                            "QR_PAYMENT ...; direction DEBIT|CREDIT; payee names are not kept.",
    "fixed_deposit": "Fixed deposits: principal_band, rate, maturity_date, maturity_instruction (RENEW, CREDIT_TO_ACCOUNT); "
                     "account_ref = the account it pays out to.",
    "standing_order": "Standing orders: payee_group (FINANCE_COMPANY_LEASE, INSURANCE_PREMIUM, UTILITY ...), amount, next_date.",
    "loan": "The bank's own loans: loan_product, product_type, outstanding_lkr, monthly_instalment_lkr, remaining_months, status "
             "(ACTIVE, IN_ARREARS, CLOSED), days_past_due, missed_payments_12m.",
    "loan_repayment": "Each loan instalment: due_date, paid_date, status ON_TIME|LATE|MISSED, days_late.",
    "loan_application": "Loan applications: product_type, amount_band, purpose, status (SUBMITTED, IN_REVIEW, APPROVED, "
                         "DECLINED, WITHDRAWN), channel.",
}
HIDDEN = {"load_log", "source_file", "source_call", "loaded_at", "content_hash", "updated_at"}


def connect(dept: str):
    return psycopg.connect(host=os.environ.get("PGHOST", "127.0.0.1"), port=int(os.environ.get("PGPORT", "5433")),
                           user=os.environ.get("PGUSER", "card_offer_agent_ro"), password=os.environ.get("PGPASSWORD", ""),
                           dbname=DEPARTMENTS[dept], autocommit=True, connect_timeout=3)


def plain(v):
    if isinstance(v, decimal.Decimal):
        return float(v)
    if isinstance(v, (dt.date, dt.datetime)):
        return v.isoformat()
    return v


def rows(dept: str, sql: str, params=()) -> list[dict]:
    with connect(dept) as db, db.cursor() as cur:
        cur.execute(sql, params)
        names = [d.name for d in cur.description]
        return [{n: plain(v) for n, v in zip(names, r)} for r in cur.fetchall()]


# ---------------------------------------------------------------- catalog and query

def catalog() -> dict:
    out = {}
    for dept in DEPARTMENTS:
        try:
            cols = rows(dept, "SELECT table_name, column_name FROM information_schema.columns "
                              "WHERE table_schema = 'public' ORDER BY table_name, ordinal_position")
        except Exception:
            continue                               # a department not set up yet
        tables = {}
        for c in cols:
            if c["table_name"] in HIDDEN or c["column_name"] in HIDDEN:
                continue
            tables.setdefault(c["table_name"], []).append(c["column_name"])
        out[dept] = {"name": DEPT_NAMES[dept], "database": DEPARTMENTS[dept],
                     "tables": [{"table": t, "columns": cs, "note": TABLE_NOTES.get(t, "")} for t, cs in tables.items()]}
    return {"departments": out,
            "rules": ["Customers appear only as pseudonyms (customer_ref R-xxxx); cards K-, accounts A-, deposits F-, "
                      "loans L-, applications P-. The same customer_ref is the same person in every department.",
                      "One SELECT per call, on one department's database (no joins across departments: query each and "
                      "combine the results yourself). At most 200 rows; aggregate (COUNT, SUM, GROUP BY) instead of "
                      "pulling raw rows.", "Amounts are LKR. Dates are ISO dates."]}


def query(body: dict) -> dict:
    dept, sql = str(body.get("department", "")).lower().strip(), str(body.get("sql", "")).strip().rstrip(";").strip()
    if dept not in DEPARTMENTS:
        return {"error": f"department must be one of {', '.join(DEPARTMENTS)}"}
    if ";" in sql or not re.match(r"(?is)^\s*(select|with)\b", sql):
        return {"error": "Only one SELECT statement (WITH ... SELECT is fine) is allowed."}
    try:
        with connect(dept) as db, db.cursor() as cur:
            cur.execute(sql)
            names = [d.name for d in cur.description]
            got = cur.fetchmany(MAX_ROWS + 1)
        out = [{n: plain(v) for n, v in zip(names, r)} for r in got[:MAX_ROWS]]
        return {"rows": out, "rowCount": len(out), "truncated": len(got) > MAX_ROWS}
    except Exception as e:
        return {"error": str(e).strip().splitlines()[0]}


# ---------------------------------------------------------------- bank events

def lkr(v) -> str:
    return f"LKR {float(v):,.0f}"


def band(b) -> str:
    """LKR_2M_5M -> LKR 2M–5M"""
    return str(b or "").replace("LKR_", "LKR ").replace("_PLUS", "+").replace("_", "–")


def ev(eid, kind, dept, title, detail, customer=None, at=None, severity="info", facts=None):
    return {"id": eid, "type": kind, "department": dept, "departmentName": DEPT_NAMES[dept], "title": title,
            "detail": detail, "customerRef": customer, "occurredAt": at, "severity": severity, "facts": facts or {}}


def detect(today: dt.date) -> list[dict]:
    out = []

    def safe(fn):
        try:
            out.extend(fn())
        except Exception:
            pass                                   # a department or table not loaded yet: no events from it

    def fd_maturing():
        r = rows("core", "SELECT fixed_deposit_ref, customer_ref, principal_band, rate_pct, maturity_date, maturity_instruction "
                         "FROM fixed_deposit WHERE maturity_date BETWEEN %s AND %s ORDER BY maturity_date",
                 (today - dt.timedelta(days=7), today + dt.timedelta(days=60)))
        res = []
        for f in r:
            d = (dt.date.fromisoformat(f["maturity_date"]) - today).days
            when = f"matured {-d} days ago" if d < 0 else ("matures today" if d == 0 else f"matures in {d} days")
            res.append(ev(f"fd-maturing:{f['fixed_deposit_ref']}", "FD_MATURING", "core", "Fixed deposit maturing",
                          f"Fixed deposit {f['fixed_deposit_ref']} ({band(f['principal_band'])}, {f['rate_pct']}%) {when}, on "
                          f"{f['maturity_date']}; instruction: {f['maturity_instruction'].replace('_', ' ').lower()}.",
                          f["customer_ref"], f["maturity_date"], "warn" if abs(d) <= 14 else "info", f))
        return res

    def other_lender():
        r = rows("core", "SELECT customer_ref, category, channel, COUNT(*) AS payments, ROUND(AVG(amount_lkr)) AS amount, "
                         "MIN(posted_date) AS since, MAX(posted_date) AS last FROM account_transaction "
                         "WHERE category IN ('LOAN_REPAYMENT', 'LEASE_REPAYMENT') AND direction = 'DEBIT' "
                         "GROUP BY 1, 2, 3 HAVING COUNT(*) >= 6 ORDER BY 1")
        return [ev(f"other-lender:{x['customer_ref']}:{x['category']}", "EXTERNAL_LENDER_PAYMENTS", "core",
                   "Regular repayments to another lender",
                   f"{x['payments']} monthly {x['category'].replace('_', ' ').lower()} debits of about {lkr(x['amount'])} "
                   f"by {x['channel'].replace('_', ' ').lower()} since {x['since']}; the lender is not this bank.",
                   x["customer_ref"], x["last"], "info", x) for x in r]

    def idle_balance():
        r = rows("core", "SELECT a.customer_ref, a.balance_band, c.segment FROM account a JOIN customer c USING (customer_ref) "
                         "WHERE a.balance_band IN ('LKR_1M_2M', 'LKR_2M_5M', 'LKR_5M_10M', 'LKR_10M_PLUS') "
                         "AND NOT EXISTS (SELECT 1 FROM fixed_deposit f WHERE f.customer_ref = a.customer_ref)")
        return [ev(f"idle-balance:{x['customer_ref']}", "IDLE_BALANCE", "core", "Large balance with no deposit",
                   f"Savings balance {band(x['balance_band'])} ({x['segment'].lower()} "
                   f"segment) and no fixed deposit or investment with the bank.", x["customer_ref"], None, "info", x) for x in r]

    def building_spend():
        r = rows("cards", "SELECT t.customer_ref, SUM(t.amount_lkr) AS spend, COUNT(*) AS visits, "
                          "STRING_AGG(DISTINCT x.brand, ', ') AS brands, MAX(to_char(t.posted_date, 'YYYY-MM')) AS last_month "
                          "FROM card_transaction t JOIN merchant x USING (merchant_id) "
                          "WHERE t.is_visit AND x.category IN ('HARDWARE', 'HOME_IMPROVEMENT') GROUP BY 1 HAVING SUM(t.amount_lkr) >= 100000")
        return [ev(f"building-spend:{x['customer_ref']}", "BUILDING_SPEND", "cards", "Large building-material purchases",
                   f"{lkr(x['spend'])} on cards at {x['brands']} ({x['visits']} purchases, latest month {x['last_month']}).",
                   x["customer_ref"], x["last_month"], "info", x) for x in r]

    def high_utilisation():
        r = rows("cards", "SELECT card_ref, customer_ref, network, tier, utilisation_pct, credit_limit_band FROM card "
                          "WHERE status = 'ACTIVE' AND utilisation_pct >= 60 ORDER BY utilisation_pct DESC")
        return [ev(f"utilisation:{x['card_ref']}", "HIGH_UTILISATION", "cards", "Card utilisation above 60%",
                   f"Card {x['card_ref']} ({x['network'].title()} {x['tier'].title()}) is at {x['utilisation_pct']:.0f}% "
                   f"of a {band(x['credit_limit_band'])} limit.",
                   x["customer_ref"], None, "warn", x) for x in r]

    def promotions():
        r = rows("marketing", "SELECT promotion_id, merchant_brand, valid_from, valid_to, terms_text FROM promotion "
                              "WHERE valid_to >= %s ORDER BY valid_from DESC", (today,))
        return [ev(f"promotion:{x['promotion_id']}", "PROMOTION_PUBLISHED", "marketing", "Promotion published",
                   f"{x['merchant_brand']}: {x['terms_text']}", None, x["valid_from"], "info", x) for x in r]

    def arrears():
        r = rows("lending", "SELECT loan_ref, customer_ref, product_type, outstanding_lkr, monthly_instalment_lkr, "
                            "days_past_due, missed_payments_12m FROM loan WHERE status = 'IN_ARREARS' OR days_past_due > 0")
        return [ev(f"arrears:{x['loan_ref']}", "LOAN_IN_ARREARS", "lending", "Loan repayment missed",
                   f"{x['product_type'].title()} loan {x['loan_ref']} is {x['days_past_due']} days past due "
                   f"({x['missed_payments_12m']} instalments of {lkr(x['monthly_instalment_lkr'])} missed in 12 months; "
                   f"{lkr(x['outstanding_lkr'])} outstanding).", x["customer_ref"], None, "critical", x) for x in r]

    def payoff():
        r = rows("lending", "SELECT loan_ref, customer_ref, product_type, remaining_months, monthly_instalment_lkr, maturity_date "
                            "FROM loan WHERE status = 'ACTIVE' AND remaining_months BETWEEN 1 AND 3")
        return [ev(f"payoff:{x['loan_ref']}", "LOAN_NEARLY_PAID", "lending", "Loan nearly paid off",
                   f"{x['product_type'].title()} loan {x['loan_ref']} has {x['remaining_months']} instalment(s) of "
                   f"{lkr(x['monthly_instalment_lkr'])} left; final payment {x['maturity_date']}.",
                   x["customer_ref"], x["maturity_date"], "info", x) for x in r]

    def applications():
        r = rows("lending", "SELECT application_ref, customer_ref, product_type, amount_band, purpose, applied_on, status, channel "
                            "FROM loan_application WHERE status IN ('SUBMITTED', 'IN_REVIEW') ORDER BY applied_on")
        return [ev(f"application:{x['application_ref']}", "LOAN_APPLICATION", "lending", "Loan application waiting",
                   f"{x['product_type'].title()} loan application {x['application_ref']} ({band(x['amount_band'])}, "
                   f"purpose: {x['purpose']}) {x['status'].replace('_', ' ').lower()} since {x['applied_on']}, via {x['channel'].replace('_', ' ').lower()}.",
                   x["customer_ref"], x["applied_on"], "info", x) for x in r]

    for fn in (arrears, fd_maturing, applications, other_lender, building_spend, payoff, high_utilisation, idle_balance,
               promotions):
        safe(fn)
    return out


# ---------------------------------------------------------------- department dashboards

def core_overview(today: dt.date) -> dict:
    kp = rows("core", "SELECT (SELECT COUNT(*) FROM customer) AS customers, (SELECT COUNT(*) FROM account) AS accounts, "
                      "(SELECT COUNT(*) FROM fixed_deposit) AS deposits, "
                      "(SELECT COUNT(*) FROM fixed_deposit WHERE maturity_date BETWEEN %s AND %s) AS maturing, "
                      "(SELECT COUNT(DISTINCT customer_ref) FROM account_transaction WHERE category IN ('LOAN_REPAYMENT', 'LEASE_REPAYMENT')) AS other_lender",
              (today - dt.timedelta(days=7), today + dt.timedelta(days=60)))[0]
    fds = rows("core", "SELECT f.fixed_deposit_ref, f.customer_ref, f.principal_band, f.rate_pct, f.term_months, f.maturity_date, "
                       "f.maturity_instruction, c.segment FROM fixed_deposit f JOIN customer c USING (customer_ref) "
                       "ORDER BY f.maturity_date")
    for f in fds:
        f["days"] = (dt.date.fromisoformat(f["maturity_date"]) - today).days
        f["principal_band"] = band(f["principal_band"])
    segs = rows("core", "SELECT segment, COUNT(*) AS customers FROM customer GROUP BY 1 ORDER BY 2 DESC")
    events = [e for e in detect(today) if e["department"] == "core"]
    idle = sum(1 for e in events if e["type"] == "IDLE_BALANCE")
    return {"department": "core", "asOf": today.isoformat(),
            "kpis": [{"label": "customers", "value": kp["customers"]}, {"label": "fixed deposits", "value": kp["deposits"]},
                     {"label": "deposits maturing in 60 days", "value": kp["maturing"]},
                     {"label": "customers paying another lender", "value": kp["other_lender"]},
                     {"label": "large balances with no deposit", "value": idle}],
            "deposits": fds, "segments": segs, "events": events}


def lending_overview(today: dt.date) -> dict:
    kp = rows("lending", "SELECT COUNT(*) FILTER (WHERE status <> 'CLOSED') AS loans, COALESCE(SUM(outstanding_lkr), 0) AS outstanding, "
                         "COUNT(*) FILTER (WHERE status = 'IN_ARREARS' OR days_past_due > 0) AS arrears, "
                         "COALESCE(SUM(outstanding_lkr) FILTER (WHERE status = 'IN_ARREARS' OR days_past_due > 0), 0) AS at_risk "
                         "FROM loan")[0]
    apps_waiting = rows("lending", "SELECT COUNT(*) AS n FROM loan_application WHERE status IN ('SUBMITTED', 'IN_REVIEW')")[0]["n"]
    loans = rows("lending", "SELECT loan_ref, customer_ref, product_type, outstanding_lkr, rate_pct, monthly_instalment_lkr, "
                            "remaining_months, status, days_past_due, missed_payments_12m, next_due_date FROM loan "
                            "ORDER BY days_past_due DESC, outstanding_lkr DESC")
    apps = rows("lending", "SELECT application_ref, customer_ref, product_type, amount_band, purpose, applied_on, status, channel "
                           "FROM loan_application ORDER BY applied_on DESC")
    for a in apps:
        a["amount_band"] = band(a["amount_band"])
    by_product = rows("lending", "SELECT product_type, COUNT(*) AS loans, SUM(outstanding_lkr) AS outstanding FROM loan "
                                 "WHERE status <> 'CLOSED' GROUP BY 1 ORDER BY 3 DESC")
    return {"department": "lending", "asOf": today.isoformat(),
            "kpis": [{"label": "active loans", "value": kp["loans"]}, {"label": "outstanding", "value": lkr(kp["outstanding"])},
                     {"label": "loans in arrears", "value": kp["arrears"]}, {"label": "outstanding at risk", "value": lkr(kp["at_risk"])},
                     {"label": "applications waiting", "value": apps_waiting}],
            "loans": loans, "applications": apps, "byProduct": by_product,
            "events": [e for e in detect(today) if e["department"] == "lending"]}


OVERVIEWS = {"core": core_overview, "lending": lending_overview}


# ---------------------------------------------------------------- service

class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body):
        data = json.dumps(body, default=str).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/health":
            self._send(200, {"status": "UP", "service": "curated data API"})
        elif self.path == "/catalog":
            self._send(200, catalog())
        elif self.path.startswith("/overview/") and self.path.split("/")[-1] in OVERVIEWS:
            try:
                self._send(200, OVERVIEWS[self.path.split("/")[-1]](dt.date.today()))
            except Exception as e:
                self._send(500, {"error": str(e).strip().splitlines()[0]})
        elif self.path.startswith("/events"):
            self._send(200, {"asOf": dt.date.today().isoformat(), "events": detect(dt.date.today())})
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/query":
            return self._send(404, {"error": "not found"})
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        except ValueError:
            return self._send(400, {"error": "body must be JSON"})
        self._send(200, query(body))

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(os.environ.get("DATA_API_PORT", "8097"))
    print(f"curated data API on http://127.0.0.1:{port} (read-only, as {os.environ.get('PGUSER', 'card_offer_agent_ro')})")
    ThreadingHTTPServer((os.environ.get("BIND_HOST", "127.0.0.1"), port), Handler).serve_forever()
