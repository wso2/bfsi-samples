#!/usr/bin/env python3
"""Raw → curated, per source system (DATA_SPEC_V2.md).

Reads the raw landing zone (../raw): the Finacle core banking extracts, the card management system's card master and
posting files, the CMS product, LOS application and promotions APIs, and the merchant alias reference; and loads the
four department databases:
    cards_curated       card, product, merchant, card_transaction
    marketing_curated   promotion, promotion_tier, offer_history (written by the offer workflow)
    core_curated        customer, account, account_transaction, fixed_deposit, standing_order
    lending_curated     loan, loan_repayment, loan_application
Every file's control records are checked (row count, hash total); codes are decoded with Finacle's reference code table
(RCT); people, cards and accounts are pseudonymised through the vault; amounts are banded; and free text is dropped.
Nothing is pre-computed for the engine: no summaries, no aggregates. The Context Engine reads the curated rows as they
are, raw card transactions included, and works the rest out itself. Rows are rewritten only when their content changes,
so the engine re-reads only what changed.

    python3 curate.py once        one load of everything new, then exit
    python3 curate.py serve       keep loading every CURATE_EVERY seconds; HTTP on CURATE_PORT:
                                    POST /curate          load now (the workflow calls it when an offer is published)
                                    GET  /status          the last run: what each source loaded or rejected
                                    POST /offer-history   the offer workflow records an offer or its outcome
                                    POST /demo-reset      back to the source data

Settings (environment): PGHOST, PGPORT (5433), PGUSER (curation_writer), PGPASSWORD, RAW_DIR (../raw),
RAW_API_URL (the source systems' APIs, http://127.0.0.1:8096; the files under raw/api are read when it is down),
VAULT_SECRET (keys the pseudonyms), CURATE_PORT (8095), CURATE_EVERY (30).
Needs psycopg 3:  pip install "psycopg[binary]"   (or: uv run --with "psycopg[binary]" curate.py serve)
"""
import csv
import datetime as dt
import hashlib
import hmac
import json
import os
import re
import statistics
import sys
import threading
import time
import traceback
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import psycopg

HERE = Path(__file__).resolve().parent
RAW = Path(os.environ.get("RAW_DIR", HERE.parent / "raw")).resolve()
RAW_API = os.environ.get("RAW_API_URL", "http://127.0.0.1:8096")
VAULT_SECRET = os.environ.get("VAULT_SECRET", "demo-vault-secret-change-me").encode()
VAULT_SEED = HERE / "vault_seed.csv"        # customer pseudonyms the mock bank already uses (GET /refs/{ref})
DAYS = ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"]
DAY_NAMES = {"MON": "Mondays", "TUE": "Tuesdays", "WED": "Wednesdays", "THU": "Thursdays", "FRI": "Fridays",
             "SAT": "Saturdays", "SUN": "Sundays"}


def connect(db: str):
    return psycopg.connect(host=os.environ.get("PGHOST", "127.0.0.1"), port=int(os.environ.get("PGPORT", "5433")),
                           user=os.environ.get("PGUSER", "curation_writer"), password=os.environ.get("PGPASSWORD", "change-me"),
                           dbname=db, autocommit=False)


def lkr(v) -> str:
    return f"LKR {float(v):,.0f}"


def chash(*parts) -> str:
    return hashlib.sha256("\x1f".join("" if p is None else str(p) for p in parts).encode()).hexdigest()


# ---------------------------------------------------------------- bands (the design's examples: LKR_250K_500K, AGE_35_44)

def money_band(v: float) -> str:
    edges = [(0, "LKR_0_100K"), (100_000, "LKR_100K_250K"), (250_000, "LKR_250K_500K"), (500_000, "LKR_500K_1M"),
             (1_000_000, "LKR_1M_2M"), (2_000_000, "LKR_2M_5M"), (5_000_000, "LKR_5M_10M"), (10_000_000, "LKR_10M_PLUS")]
    band = edges[0][1]
    for edge, name in edges:
        if v >= edge:
            band = name
    return band


def limit_band(v: float) -> str:
    """Credit limits: the bands upper-inclusive (500,000 is LKR_250K_500K, as in the design's example)."""
    for top, name in [(100_000, "LKR_0_100K"), (250_000, "LKR_100K_250K"), (500_000, "LKR_250K_500K"),
                      (1_000_000, "LKR_500K_1M"), (2_000_000, "LKR_1M_2M")]:
        if v <= top:
            return name
    return "LKR_2M_PLUS"


def age_band(birth_year, on: dt.date) -> str | None:
    if not birth_year:
        return None
    age = on.year - int(birth_year)
    for lo, hi in [(18, 24), (25, 34), (35, 44), (45, 54), (55, 64)]:
        if lo <= age <= hi:
            return f"AGE_{lo}_{hi}"
    return "AGE_65_PLUS" if age >= 65 else "AGE_UNDER_18"


# ---------------------------------------------------------------- the pseudonym vault

class Vault:
    PREFIX = {"customer": "R", "card": "K", "account": "A", "fixed_deposit": "F", "loan": "L", "loan_application": "P"}

    def __init__(self):
        self.db = connect("vault")
        self.cache = {}
        with self.db.cursor() as cur:
            cur.execute("SELECT kind, real_value, pseudonym FROM pseudonyms")
            for kind, real, p in cur.fetchall():
                self.cache[(kind, real)] = p
        if VAULT_SEED.exists():          # keep the pseudonyms the rest of the demo already uses
            for row in csv.DictReader(open(VAULT_SEED)):
                self._store(row["kind"], row["real_value"], row["pseudonym"])
        self.db.commit()

    def _store(self, kind, real, p):
        if (kind, real) in self.cache:
            return self.cache[(kind, real)]
        with self.db.cursor() as cur:
            cur.execute("INSERT INTO pseudonyms (kind, real_value, pseudonym) VALUES (%s, %s, %s) "
                        "ON CONFLICT (kind, real_value) DO NOTHING", (kind, real, p))
        self.cache[(kind, real)] = p
        return p

    def ref(self, kind: str, real: str) -> str:
        """A stable pseudonym: R-xxxx, K-xxxx, A-xxxx, F-xxxx, L-xxxx or P-xxxx (HMAC of the value; 4 more hex on a collision)."""
        if (kind, real) in self.cache:
            return self.cache[(kind, real)]
        taken = set(self.cache.values())
        digest = hmac.new(VAULT_SECRET, f"{kind}:{real}".encode(), hashlib.sha256).hexdigest().upper()
        for n in (4, 6, 8, 12):
            p = f"{self.PREFIX[kind]}-{digest[:n]}"
            if p not in taken:
                return self._store(kind, real, p)
        raise RuntimeError("vault: no free pseudonym")

    def known(self, kind: str, real: str) -> bool:
        return (kind, real) in self.cache

    def commit(self):
        self.db.commit()


# ---------------------------------------------------------------- reading the landing zone

def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def latest(pattern: str) -> Path | None:
    files = sorted(RAW.glob(pattern))
    return files[-1] if files else None


def api_get(path: str, fallback: Path):
    """The APIs (CMS products, LOS applications, promotions); the saved responses are used when they are down."""
    try:
        with urllib.request.urlopen(RAW_API + path, timeout=5) as r:
            return json.load(r), f"GET {path}"
    except Exception:
        return json.loads(fallback.read_text()), f"GET {path} (saved response)"


class Rejected(Exception):
    """A file whose control records don't match its rows: the whole file is refused, yesterday's data kept."""


def read_finacle(path: Path, amount_col: str | None = None) -> tuple[dt.date, list[dict]]:
    """A Finacle extract: H header (table, business date), C column names, D rows, T trailer (count, hash total)."""
    lines = path.read_text().splitlines()
    if not lines or not lines[0].startswith("H|") or not lines[-1].startswith("T|"):
        raise Rejected("no H header or T trailer record")
    head = lines[0].split("|")
    table = path.name.split("_")[1]
    if head[1] != table:
        raise Rejected(f"header names table {head[1]}, the file name {table}")
    business = dt.datetime.strptime(head[2], "%d%m%Y").date()
    cols = next((l.split("|")[1:] for l in lines if l.startswith("C|")), None)
    if cols is None:
        raise Rejected("no C column record")
    rows = [dict(zip(cols, l.split("|")[1:])) for l in lines if l.startswith("D|")]
    _, count, total = lines[-1].split("|")
    if int(count) != len(rows):
        raise Rejected(f"{len(rows)} rows, the trailer says {count}")
    if amount_col:
        got = round(sum(float(r[amount_col] or 0) for r in rows), 2)
        if abs(got - float(total)) > 0.005:
            raise Rejected(f"{amount_col} total {got:.2f}, the trailer says {float(total):.2f}")
    return business, [r for r in rows if r.get("DEL_FLG", "N") != "Y"]


def fin_date(v: str) -> dt.date | None:
    return dt.datetime.strptime(v, "%d-%m-%Y").date() if v else None


def finacle_file(db, source, table, rep, amount_col=None, force=False):
    """The latest extract of a Finacle table: (path, digest, business date, rows), or None when it was loaded already or
    is refused."""
    path = latest(f"finacle/FIN_{table}_*.dat")
    if path is None:
        return None
    digest = sha(path)
    if logged(db, source, path.name, digest) and not force:
        return None
    try:
        business, rows = read_finacle(path, amount_col)
    except Rejected as e:
        log_load(db, source, path.name, digest, None, 0, "REJECTED", f"{e}; yesterday's data kept")
        rep.add(source, path.name, "REJECTED", None, 0, f"{e}; yesterday's data kept")
        return None
    return path, digest, business, rows


class Codes:
    """Finacle's reference code table (RCT): REF_REC_TYPE + REF_CODE → description and attributes."""

    def __init__(self):
        path = latest("finacle/FIN_RCT_*.dat")
        if path is None:
            raise RuntimeError("no Finacle reference code table (FIN_RCT) in the landing zone")
        _, rows = read_finacle(path)
        self.rows = {(r["REF_REC_TYPE"], r["REF_CODE"]): r for r in rows}

    def desc(self, kind: str, code: str) -> str:
        r = self.rows.get((kind, code))
        if r is None:
            raise ValueError(f"code {kind}/{code} is not in the reference code table")
        return r["REF_DESC"]

    def attrs(self, kind: str, code: str) -> tuple[str, str]:
        self.desc(kind, code)
        r = self.rows[(kind, code)]
        return r["REF_ATTR1"], r["REF_ATTR2"]


def finacle_accounts() -> dict:
    """GAM, read once per run: ACID → the account (number, CIF, scheme)."""
    path = latest("finacle/FIN_GAM_*.dat")
    if path is None:
        return {}
    _, rows = read_finacle(path, "CLR_BAL_AMT")
    return {r["ACID"]: r for r in rows}


class Report:
    def __init__(self):
        self.started = dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")
        self.sources = []

    def add(self, source, file, status, rows_in=None, rows_loaded=None, report=""):
        self.sources.append({"source": source, "file": file, "status": status, "rowsIn": rows_in,
                             "rowsLoaded": rows_loaded, "report": report})

    def as_dict(self):
        return {"startedAt": self.started, "finishedAt": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
                "sources": self.sources}


def logged(db, source: str, name: str, digest: str) -> bool:
    with db.cursor() as cur:
        cur.execute("SELECT 1 FROM load_log WHERE source = %s AND content_sha = %s AND status = 'LOADED'", (source, digest))
        return cur.fetchone() is not None


def log_load(db, source, name, digest, rows_in, rows_loaded, status, report):
    with db.cursor() as cur:
        cur.execute("INSERT INTO load_log (source, source_file, content_sha, rows_in, rows_loaded, status, report) "
                    "VALUES (%s, %s, %s, %s, %s, %s, %s)", (source, name, digest, rows_in, rows_loaded, status, report))


def upsert(db, table: str, key: str, row: dict, hashed: list[str]) -> int:
    """Insert or update one row; an unchanged row is not touched (its updated_at stays)."""
    row = dict(row)
    row["content_hash"] = chash(*(row.get(c) for c in hashed))
    cols = list(row)
    sets = ", ".join(f"{c} = EXCLUDED.{c}" for c in cols if c != key)
    sql = (f"INSERT INTO {table} ({', '.join(cols)}, updated_at) VALUES ({', '.join(['%s'] * len(cols))}, now()) "
           f"ON CONFLICT ({key}) DO UPDATE SET {sets}, loaded_at = now(), updated_at = now() "
           f"WHERE {table}.content_hash IS DISTINCT FROM EXCLUDED.content_hash")
    with db.cursor() as cur:
        cur.execute(sql, [row[c] for c in cols])
        return cur.rowcount


def remove_missing(db, table: str, key: str, keep: list[str]) -> int:
    with db.cursor() as cur:
        cur.execute(f"DELETE FROM {table} WHERE NOT ({key} = ANY(%s))", (keep,))
        return cur.rowcount


# ---------------------------------------------------------------- the checks every load runs

PII = [(re.compile(r"\b\d{12}\b|\b\d{9}[VvXx]\b"), "NIC"), (re.compile(r"\+94\d{9}\b|\b07\d{8}\b"), "phone"),
       (re.compile(r"\b\d{16}\b"), "full card number")]


def pii_scan(rows: list[dict], what: str):
    """No name, NIC, phone or full card number in any stored table: stop the load."""
    for r in rows:
        for v in r.values():
            if isinstance(v, str):
                for rx, kind in PII:
                    if rx.search(v):
                        raise RuntimeError(f"PII scan: a {kind} reached {what}; load stopped")


# ---------------------------------------------------------------- Finacle CMG → core.customer

def load_cmg(core, vault, codes, rep):
    got = finacle_file(core, "FIN.CMG", "CMG", rep)
    if not got:
        return
    path, digest, snap, rows = got
    out = []
    for r in rows:
        ref = vault.ref("customer", r["CIF_ID"])
        dob = fin_date(r["CUST_DOB"])
        band = age_band(dob.year if dob else None, snap)
        since = fin_date(r["CUST_OPN_DATE"])
        years = (snap - since).days // 365
        segment = codes.desc("SEGMENT", r["SEGMENTATION_CLASS"])
        income = codes.desc("INCOME_SLAB", r["CUST_INCOME_SLAB"]) if r["CUST_INCOME_SLAB"] else None
        city = codes.desc("CITY", r["CUST_COMMU_CITY_CODE"]).upper()
        status = {"ACT": "ACTIVE", "DOR": "DORMANT", "CLS": "CLOSED"}.get(r["CUST_STAT_CODE"], r["CUST_STAT_CODE"])
        out.append({"customer_ref": ref, "segment": segment, "customer_since": since, "age_band": band, "city": city,
                    "income_band": income, "status": status,
                    "source_file": path.name})
    pii_scan(out, "core.customer")
    changed = sum(upsert(core, "customer", "customer_ref", o,
                         ["segment", "customer_since", "age_band", "city", "income_band", "status"]) for o in out)
    note = "name, NIC, phone, sex dropped; date of birth banded; codes decoded"
    log_load(core, "FIN.CMG", path.name, digest, len(rows), changed, "LOADED", note)
    rep.add("FIN.CMG", path.name, "LOADED", len(rows), changed, note)


# ---------------------------------------------------------------- Finacle GAM, HTD, TAM + ITC, SIMT → core

def load_gam(core, vault, codes, accounts, rep):
    got = finacle_file(core, "FIN.GAM", "GAM", rep, "CLR_BAL_AMT")
    if not got:
        return
    path, digest, snap, rows = got
    out = []
    for r in rows:
        if r["SCHM_TYPE"] != "SBA":                # deposits and loans have tables of their own
            continue
        ref, acct = vault.ref("customer", r["CIF_ID"]), vault.ref("account", r["FORACID"])
        kind = codes.desc("SCHEME", r["SCHM_CODE"])
        band = money_band(float(r["CLR_BAL_AMT"]))
        status = "CLOSED" if r["ACCT_CLS_FLG"] == "Y" else ("FROZEN" if r["FREZ_CODE"] else "ACTIVE")
        opened = fin_date(r["ACCT_OPN_DATE"])
        out.append({"account_ref": acct, "customer_ref": ref, "account_type": "SAVINGS", "currency": r["ACCT_CRNCY_CODE"],
                    "status": status, "opened_on": opened, "balance_band": band,
                    "source_file": path.name})
    pii_scan(out, "core.account")
    changed = sum(upsert(core, "account", "account_ref", o,
                         ["customer_ref", "account_type", "currency", "status", "opened_on", "balance_band"])
                  for o in out)
    remove_missing(core, "account", "account_ref", [o["account_ref"] for o in out])
    note = "account number pseudonymised; balance banded; savings accounts only (deposits and loans in their tables)"
    log_load(core, "FIN.GAM", path.name, digest, len(rows), changed, "LOADED", note)
    rep.add("FIN.GAM", path.name, "LOADED", len(rows), changed, note)


def category_of(channel: str, direction: str, narrative: str) -> str:
    n = narrative.upper()
    if channel == "SALARY":
        return "SALARY"
    if "LEASE" in n:
        return "LEASE_REPAYMENT"
    if re.search(r"\bLN\b|LN/|LOAN|LN PYMT", n):
        return "LOAN_REPAYMENT"
    return {"LANKAQR": "QR_PAYMENT", "CASH_WITHDRAWAL": "CASH", "STANDING_ORDER": "STANDING_ORDER",
            "CEFT": "TRANSFER_OUT" if direction == "DEBIT" else "TRANSFER_IN"}.get(channel, "OTHER")


def load_htd(core, vault, codes, accounts, rep):
    files = 0
    for path in sorted(RAW.glob("finacle/FIN_HTD_*.dat")):
        digest = sha(path)
        if logged(core, "FIN.HTD", path.name, digest):
            continue
        try:
            _, rows = read_finacle(path, "TRAN_AMT")
        except Rejected as e:
            log_load(core, "FIN.HTD", path.name, digest, None, 0, "REJECTED", f"{e}; whole file rejected")
            rep.add("FIN.HTD", path.name, "REJECTED", None, 0, f"{e}; whole file rejected")
            continue
        loaded = 0
        with core.cursor() as cur:
            for r in rows:
                acct = accounts.get(r["ACID"])
                if acct is None:
                    raise RuntimeError(f"{path.name}: account {r['ACID']} is not in GAM")
                direction = "CREDIT" if r["PART_TRAN_TYPE"] == "C" else "DEBIT"
                channel = codes.desc("TRAN_RMKS", r["TRAN_RMKS"])
                when = dt.datetime.strptime(r["PSTD_DATE"], "%d-%m-%Y %H:%M:%S")
                cur.execute(
                    "INSERT INTO account_transaction (txn_id, account_ref, customer_ref, txn_datetime, posted_date, amount_lkr, "
                    "direction, channel, category, source_file) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s) ON CONFLICT DO NOTHING",
                    (f"{r['TRAN_ID']}-{r['PART_TRAN_SRL_NUM']}", vault.ref("account", acct["FORACID"]),
                     vault.ref("customer", acct["CIF_ID"]), when, fin_date(r["TRAN_DATE"]), r["TRAN_AMT"], direction, channel,
                     category_of(channel, direction, r["TRAN_PARTICULAR"]), path.name))
                loaded += cur.rowcount
        log_load(core, "FIN.HTD", path.name, digest, len(rows), loaded, "LOADED", "particulars dropped; category derived")
        files += 1
    if files:
        rep.add("FIN.HTD", f"{files} HTD files", "LOADED", None, None, "particulars dropped; category derived")


def interest_rates() -> dict:
    """ITC: ACID → the rate (base + preferential)."""
    path = latest("finacle/FIN_ITC_*.dat")
    if path is None:
        return {}
    _, rows = read_finacle(path)
    return {r["ENTITY_ID"]: round(float(r["BASE_PCNT"]) + float(r["PREF_PCNT"]), 2) for r in rows}


def load_tam(core, vault, accounts, rates, rep):
    got = finacle_file(core, "FIN.TAM", "TAM", rep, "DEPOSIT_AMOUNT")
    if not got:
        return
    path, digest, _, rows = got
    out = []
    for r in rows:
        acct = accounts[r["ACID"]]
        ref, fd = vault.ref("customer", acct["CIF_ID"]), vault.ref("fixed_deposit", acct["FORACID"])
        pays_to = vault.ref("account", accounts[r["REPAYMENT_ACID"]]["FORACID"]) if r["REPAYMENT_ACID"] else None
        band = money_band(float(r["DEPOSIT_AMOUNT"]))
        rate = rates[r["ACID"]]
        instruction = "RENEW" if r["AUTO_RENEWAL_FLG"] == "Y" else "CREDIT_TO_ACCOUNT"
        start, maturity = fin_date(r["OPEN_EFFECTIVE_DATE"]), fin_date(r["MATURITY_DATE"])
        out.append({"fixed_deposit_ref": fd, "customer_ref": ref, "account_ref": pays_to, "principal_band": band,
                    "rate_pct": rate, "term_months": int(r["DEPOSIT_PERIOD_MTHS"]), "start_date": start,
                    "maturity_date": maturity, "maturity_instruction": instruction,
                    "source_file": path.name})
    changed = sum(upsert(core, "fixed_deposit", "fixed_deposit_ref", o,
                         ["customer_ref", "account_ref", "principal_band", "rate_pct", "term_months", "start_date",
                          "maturity_date", "maturity_instruction"]) for o in out)
    remove_missing(core, "fixed_deposit", "fixed_deposit_ref", [o["fixed_deposit_ref"] for o in out])
    note = "deposit number pseudonymised; principal banded; rate from ITC"
    log_load(core, "FIN.TAM", path.name, digest, len(rows), changed, "LOADED", note)
    rep.add("FIN.TAM", path.name, "LOADED", len(rows), changed, note)


def load_simt(core, vault, codes, accounts, rep):
    got = finacle_file(core, "FIN.SIMT", "SIMT", rep, "AMOUNT")
    if not got:
        return
    path, digest, _, rows = got
    out = []
    for r in rows:
        ref, acct = vault.ref("customer", r["CIF_ID"]), vault.ref("account", accounts[r["DR_ACID"]]["FORACID"])
        group = codes.desc("SI_PURPOSE", r["PURPOSE_CODE"])
        freq = {"M": "MONTHLY", "W": "WEEKLY", "Q": "QUARTERLY", "Y": "YEARLY"}[r["SI_FREQ_TYPE"]]
        sid, next_date = f"SO-{r['SI_SRL_NUM']}", fin_date(r["NEXT_EXEC_DATE"])
        out.append({"standing_order_id": sid, "account_ref": acct, "customer_ref": ref, "payee_group": group,
                    "amount_lkr": r["AMOUNT"], "frequency": freq, "next_date": next_date,
                    "source_file": path.name})
    changed = sum(upsert(core, "standing_order", "standing_order_id", o,
                         ["account_ref", "customer_ref", "payee_group", "amount_lkr", "frequency", "next_date"])
                  for o in out)
    remove_missing(core, "standing_order", "standing_order_id", [o["standing_order_id"] for o in out])
    log_load(core, "FIN.SIMT", path.name, digest, len(rows), changed, "LOADED", "payee name dropped; purpose decoded")
    rep.add("FIN.SIMT", path.name, "LOADED", len(rows), changed, "payee name dropped; purpose decoded")


# ---------------------------------------------------------------- Finacle LDT, LAM + LRS + ITC + COLMST, LOS → lending

def add_months(d: dt.date, n: int) -> dt.date:
    y, m = divmod(d.month - 1 + n, 12)
    return dt.date(d.year + y, m + 1, min(d.day, 28))


def load_ldt(lending, vault, accounts, rep) -> bool:
    """LDT → lending.loan_repayment: each instalment demanded, paid when the adjusted amount covers it."""
    got = finacle_file(lending, "FIN.LDT", "LDT", rep, "DMD_AMT")
    if not got:
        return False
    path, digest, snap, rows = got
    loaded = 0
    with lending.cursor() as cur:
        for r in rows:
            acct = accounts[r["ACID"]]
            due = fin_date(r["DMD_DATE"])
            paid = fin_date(r["LAST_ADJ_DATE"]) if float(r["TOT_ADJ_AMT"] or 0) >= float(r["DMD_AMT"]) else None
            if paid is None:
                status, late = ("MISSED", (snap - due).days) if due < snap else ("ON_TIME", 0)
            else:
                late = max(0, (paid - due).days)
                status = "LATE" if late > 0 else "ON_TIME"
            cur.execute(
                "INSERT INTO loan_repayment (repayment_id, loan_ref, customer_ref, due_date, paid_date, amount_lkr, status, "
                "days_late, source_file) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s) ON CONFLICT (repayment_id) DO UPDATE SET "
                "paid_date = EXCLUDED.paid_date, amount_lkr = EXCLUDED.amount_lkr, status = EXCLUDED.status, "
                "days_late = EXCLUDED.days_late, source_file = EXCLUDED.source_file, loaded_at = now()",
                ("RP" + chash(r["ACID"], r["SHDL_NUM"])[:10].upper(), vault.ref("loan", acct["FORACID"]),
                 vault.ref("customer", acct["CIF_ID"]), due, paid, r["DMD_AMT"], status, late, path.name))
            loaded += cur.rowcount
    note = "loan account and CIF pseudonymised; status derived from the demand and its adjustment"
    log_load(lending, "FIN.LDT", path.name, digest, len(rows), loaded, "LOADED", note)
    rep.add("FIN.LDT", path.name, "LOADED", len(rows), loaded, note)
    return True


def load_lam(lending, vault, codes, accounts, rates, rep, force=False):
    """LAM → lending.loan, with the instalment (LRS), rate (ITC), collateral (COLMST) and balance (GAM); missed
    instalments, days past due and the status come from the repayments (LDT) and the business date."""
    got = finacle_file(lending, "FIN.LAM", "LAM", rep, "DIS_AMT", force)
    if not got:
        return
    path, digest, snap, rows = got
    flows = {r["ACID"]: r for r in read_finacle(latest("finacle/FIN_LRS_*.dat"), "FLOW_AMT")[1]}
    colls = {r["ACID"]: r for r in read_finacle(latest("finacle/FIN_COLMST_*.dat"))[1]}
    out = []
    for r in rows:
        acct = accounts[r["ACID"]]
        ref, loan = vault.ref("customer", acct["CIF_ID"]), vault.ref("loan", acct["FORACID"])
        kind, product = codes.attrs("SCHEME", acct["SCHM_CODE"])
        principal, term = float(r["DIS_AMT"]), int(r["REP_PERD_MTHS"])
        rate, instalment = rates[r["ACID"]], float(flows[r["ACID"]]["FLOW_AMT"])
        start = fin_date(r["DIS_SHDL_DATE"])
        maturity = fin_date(r["EI_PERD_END_DATE"])
        outstanding = abs(float(acct["CLR_BAL_AMT"]))
        with lending.cursor() as cur:
            cur.execute("SELECT due_date, status FROM loan_repayment WHERE loan_ref = %s AND due_date <= %s", (loan, snap))
            history = cur.fetchall()
        schedule = [add_months(start, i) for i in range(1, term + 1)]
        unpaid = sorted(d for d, st in history if st == "MISSED")
        remaining = sum(1 for d in schedule if d > snap)
        missed_12m = sum(1 for d in unpaid if d > add_months(snap, -12))
        dpd = (snap - unpaid[0]).days if unpaid else 0
        next_due = next((d for d in schedule if d > snap), None)
        status = "CLOSED" if acct["ACCT_CLS_FLG"] == "Y" else ("IN_ARREARS" if dpd > 0 else "ACTIVE")
        coll = colls.get(r["ACID"])
        collateral = coll["COLL_DESC"] if coll else None
        band = money_band(principal)
        missed_text = (f"{missed_12m} instalment{'s' if missed_12m != 1 else ''} missed in the last 12 months"
                       if missed_12m else "no instalments missed in the last 12 months")
        state = f"{dpd} days past due (in arrears)" if status == "IN_ARREARS" else ("closed" if status == "CLOSED" else "up to date")
        out.append({"loan_ref": loan, "customer_ref": ref, "loan_product": product, "product_type": kind,
                    "principal_band": band, "outstanding_lkr": f"{outstanding:.2f}", "rate_pct": rate, "term_months": term,
                    "start_date": start, "maturity_date": maturity, "remaining_months": remaining,
                    "monthly_instalment_lkr": f"{instalment:.2f}", "status": status, "days_past_due": dpd,
                    "missed_payments_12m": missed_12m, "next_due_date": next_due, "collateral": collateral,
                    "snapshot_date": snap,
                    "source_file": path.name})
    pii_scan(out, "lending.loan")
    changed = sum(upsert(lending, "loan", "loan_ref", o,
                         ["customer_ref", "loan_product", "product_type", "principal_band", "outstanding_lkr", "rate_pct",
                          "term_months", "start_date", "maturity_date", "remaining_months", "monthly_instalment_lkr", "status",
                          "days_past_due", "missed_payments_12m", "next_due_date", "collateral"]) for o in out)
    removed = remove_missing(lending, "loan", "loan_ref", [o["loan_ref"] for o in out])
    note = "loan account and CIF pseudonymised; principal banded; scheme decoded; arrears derived from LDT"
    log_load(lending, "FIN.LAM", path.name, digest, len(rows), changed, "LOADED", note)
    rep.add("FIN.LAM", path.name, "LOADED", len(rows), changed + removed, note)


LOS_STATUS = {"SUBMITTED": "SUBMITTED", "CREDIT_REVIEW": "IN_REVIEW", "APPROVED": "APPROVED", "REJECTED": "DECLINED"}
LOS_CHANNEL = {"BRN": "BRANCH", "MAPP": "MOBILE_APP", "WEB": "WEB"}


def load_los(lending, vault, rep):
    data, call = api_get("/los/v1/applications", RAW / "api/los/v1/applications.json")
    out = []
    for a in data["applications"]:
        ref, app = vault.ref("customer", a["cifId"]), vault.ref("loan_application", a["applicationNumber"])
        band = money_band(float(a["requestedAmount"]["amount"]))
        status, channel = LOS_STATUS[a["stage"]], LOS_CHANNEL[a["channelCode"]]
        d = a.get("decision")
        note = f" (decided {d['date']}: {d['reason'].lower()})" if d else ""
        kind = a["productType"]
        out.append({"application_ref": app, "customer_ref": ref, "product_type": kind, "amount_band": band,
                    "purpose": a.get("purpose") or None, "applied_on": a["applicationDate"], "status": status,
                    "channel": channel,
                    "source_file": call})
    pii_scan(out, "lending.loan_application")
    changed = sum(upsert(lending, "loan_application", "application_ref", o,
                         ["customer_ref", "product_type", "amount_band", "purpose", "applied_on", "status", "channel"])
                  for o in out)
    removed = remove_missing(lending, "loan_application", "application_ref", [o["application_ref"] for o in out])
    note = "application number pseudonymised; amount banded; stage and channel decoded"
    log_load(lending, "LOS", call, None, len(out), changed, "LOADED", note)
    rep.add("LOS", call, "LOADED", len(out), changed + removed, note)


def lending_steps(lending, vault, codes, accounts, rates, rep):
    repaid = load_ldt(lending, vault, accounts, rep)
    load_lam(lending, vault, codes, accounts, rates, rep, force=repaid)    # new repayments change the arrears
    load_los(lending, vault, rep)


# ---------------------------------------------------------------- CMS products API → cards.product

def load_products(cards, rep) -> dict:
    data, call = api_get("/cms/v1/products", RAW / "api/cms/v1/products.json")
    out, problems = [], []
    for p in data["products"]:
        if any(p.get(k) in (None, "") for k in ["productCode", "cmsProductCode", "name", "network", "tier", "cardType",
                                                  "annualFee", "minMonthlyIncome", "activeFrom"]):
            problems.append(f"{p.get('productCode')}: a required field is missing")
            continue
        if p.get("activeTo") and p["activeTo"] <= p["activeFrom"]:
            problems.append(f"{p['productCode']}: activeTo is not after activeFrom")
            continue
        fee, income = p["annualFee"]["amount"], p["minMonthlyIncome"]["amount"]
        out.append({"product_id": p["productCode"], "name": p["name"], "network": p["network"], "tier": p["tier"],
                    "card_type": p["cardType"], "annual_fee_lkr": fee, "min_monthly_income_lkr": income,
                    "active_from": p["activeFrom"], "active_to": p.get("activeTo"),
                    "source_call": call, "_cms": p["cmsProductCode"]})
    changed = sum(upsert(cards, "product", "product_id", {k: v for k, v in o.items() if k != "_cms"},
                         ["name", "network", "tier", "card_type", "annual_fee_lkr", "min_monthly_income_lkr", "active_from",
                          "active_to"]) for o in out)
    remove_missing(cards, "product", "product_id", [o["product_id"] for o in out])
    log_load(cards, "CMS.PROD", call, None, len(data["products"]), changed, "LOADED", "; ".join(problems))
    rep.add("CMS.PROD", call, "LOADED", len(data["products"]), changed, "; ".join(problems))
    return {o["_cms"]: o for o in out}


# ---------------------------------------------------------------- merchant aliases → cards.merchant

def load_aliases(cards, rep):
    path = RAW / "reference/merchant_aliases.csv"
    rows = list(csv.DictReader(open(path, newline="")))
    by_pattern = {}
    for r in rows:
        by_pattern.setdefault(r["pattern"], set()).add(r["merchant_id"])
    clash = [p for p, ids in by_pattern.items() if len(ids) > 1]
    if clash:
        rep.add("REF.ALIAS", path.name, "REJECTED", len(rows), 0, f"patterns map to more than one merchant: {clash}")
        return None
    merchants = {}
    for r in rows:
        m = merchants.setdefault(r["merchant_id"], {"merchant_id": r["merchant_id"], "brand": r["brand"],
                                                     "category": r["category"], "patterns": [],
                                                     "approved_by": r["approved_by"], "version": r["version"]})
        m["patterns"].append(r["pattern"])
    changed = 0
    for m in merchants.values():
        aliases = "[" + "; ".join(m["patterns"]) + "]"
        changed += upsert(cards, "merchant", "merchant_id",
                          {"merchant_id": m["merchant_id"], "brand": m["brand"], "category": m["category"], "aliases": aliases,
                           "approved_by": m["approved_by"], "version": m["version"],
                           "source_file": path.name},
                          ["brand", "category", "aliases", "approved_by", "version"])
    remove_missing(cards, "merchant", "merchant_id", list(merchants))
    rep.add("REF.ALIAS", path.name, "LOADED", len(rows), changed, f"{len(merchants)} merchants")
    # Matching: the most specific pattern (most literal characters) wins
    compiled = [(re.compile("^" + re.escape(p).replace("%", ".*").replace("_", ".") + "$", re.S), len(p.replace("%", "")),
                 ids.pop()) for p, ids in ((p, set(i)) for p, i in by_pattern.items())]
    compiled.sort(key=lambda c: -c[1])
    brands = {m["merchant_id"]: m["brand"] for m in merchants.values()}
    return compiled, brands


def match_merchant(aliases, raw: str):
    s = raw.upper().strip()
    for rx, _, mid in aliases:
        if rx.match(s):
            return mid
    return None


# ---------------------------------------------------------------- CMS card master → cards.card

CARD_STATUS = {"00": "ACTIVE", "05": "BLOCKED", "41": "LOST", "43": "STOLEN"}


def read_cms_master(path: Path) -> tuple[dt.date, list[dict]]:
    lines = path.read_text().splitlines()
    if not lines or not lines[0].startswith("HDR|") or not lines[-1].startswith("TRL|"):
        raise Rejected("no HDR or TRL record")
    business = dt.datetime.strptime(lines[0].split("|")[3], "%Y%m%d").date()
    cols = lines[1].split("|")
    rows = [dict(zip(cols, l.split("|"))) for l in lines[2:-1]]
    _, count, total = lines[-1].split("|")
    if int(count) != len(rows):
        raise Rejected(f"{len(rows)} rows, the trailer says {count}")
    if sum(int(r["CREDIT_LIMIT"]) for r in rows) != int(total):
        raise Rejected("credit limit total does not match the trailer")
    return business, rows


def load_cardmast(cards, vault, products, rep):
    path = latest("cms/CMS_CARDMAST_*.txt")
    if path is None:
        return
    digest = sha(path)
    if logged(cards, "CMS.CARD", path.name, digest):
        return
    try:
        snap, rows = read_cms_master(path)
    except Rejected as e:
        log_load(cards, "CMS.CARD", path.name, digest, None, 0, "REJECTED", f"{e}; yesterday's data kept")
        rep.add("CMS.CARD", path.name, "REJECTED", None, 0, f"{e}; yesterday's data kept")
        return
    notes, out = [], []
    for r in rows:
        if not vault.known("customer", r["CIF_NO"]):
            notes.append("CIF not in Finacle CMG for one card: loaded with a placeholder ref")
        ref, card = vault.ref("customer", r["CIF_NO"]), vault.ref("card", r["PAN"])
        p = products.get(r["CARD_PRODUCT"])
        if p is None:
            notes.append(f"CMS product {r['CARD_PRODUCT']} is not in the product catalogue")
            continue
        limit, owed = int(r["CREDIT_LIMIT"]) / 100, int(r["OUTSTANDING_BAL"]) / 100
        band = limit_band(limit)
        util = round(100 * owed / limit, 2) if limit else None
        primary = r["PRIMARY_SUPP"] == "P"
        status = CARD_STATUS.get(r["CARD_STATUS"], r["CARD_STATUS"])
        opened = dt.datetime.strptime(r["ISSUE_DATE"], "%Y%m%d").date()
        expiry = f"20{r['EXPIRY_YYMM'][:2]}-{r['EXPIRY_YYMM'][2:]}"
        out.append({"card_ref": card, "customer_ref": ref, "product_id": p["product_id"], "network": p["network"],
                    "tier": p["tier"], "card_type": p["card_type"], "status": status, "opened_on": opened,
                    "expiry_month": expiry, "credit_limit_band": band, "utilisation_pct": util, "is_primary": primary,
                    "snapshot_date": snap,
                    "source_file": path.name})
    pii_scan(out, "cards.card")
    changed = sum(upsert(cards, "card", "card_ref", o,
                         ["customer_ref", "product_id", "network", "tier", "card_type", "status", "opened_on", "expiry_month",
                          "credit_limit_band", "utilisation_pct", "is_primary"]) for o in out)
    removed = remove_missing(cards, "card", "card_ref", [o["card_ref"] for o in out])
    report = "; ".join(sorted(set(notes))) or "PAN and CIF pseudonymised; product decoded; limit banded; utilisation derived"
    log_load(cards, "CMS.CARD", path.name, digest, len(rows), changed, "LOADED", report)
    rep.add("CMS.CARD", path.name, "LOADED", len(rows), changed + removed, report)


# ---------------------------------------------------------------- CMS posted transactions (fixed width) → cards.card_transaction

POSTED = [("REC_TYPE", 1, 2), ("PAN", 3, 16), ("TXN_DATE", 19, 8), ("TXN_TIME", 27, 6), ("POST_DATE", 33, 8),
          ("TXN_CODE", 41, 2), ("BILL_AMT", 43, 12), ("BILL_CCY", 55, 3), ("TXN_AMT", 58, 12), ("TXN_CCY", 70, 3),
          ("MCC", 73, 4), ("MERCHANT_NAME", 77, 25), ("MERCHANT_CITY", 102, 13), ("COUNTRY", 115, 2),
          ("TERMINAL_ID", 117, 8), ("AUTH_CODE", 125, 6), ("POS_ENTRY_MODE", 131, 2), ("TXN_REF", 133, 12)]
TXN_CODE = {"05": "PURCHASE", "06": "REFUND", "07": "CASH_ADVANCE"}
ENTRY_MODE = {"07": "CONTACTLESS", "05": "POS", "81": "ECOM", "01": "MANUAL"}
CURRENCY = {"144": "LKR", "840": "USD", "978": "EUR", "356": "INR"}


def read_cms_posted(path: Path) -> list[dict]:
    lines = path.read_text().splitlines()
    if not lines or not lines[0].startswith("HDR") or not lines[-1].startswith("TRL"):
        raise Rejected("no HDR or TRL record")
    rows = [{k: l[s - 1:s - 1 + n] for k, s, n in POSTED} for l in lines[1:-1] if l.startswith("01")]
    count, total = int(lines[-1][3:11]), int(lines[-1][11:26])
    if count != len(rows):
        raise Rejected(f"{len(rows)} records, the trailer says {count}")
    if sum(int(r["BILL_AMT"]) for r in rows) != total:
        raise Rejected("bill amount total does not match the trailer")
    return rows


def load_posted(cards, vault, aliases, rep):
    unmapped, files = {}, 0
    for path in sorted(RAW.glob("cms/CMS_POSTED_*.txt")):
        digest = sha(path)
        if logged(cards, "CMS.POST", path.name, digest):
            continue
        try:
            rows = read_cms_posted(path)
        except Rejected as e:
            log_load(cards, "CMS.POST", path.name, digest, None, 0, "REJECTED", f"{e}; whole file rejected")
            rep.add("CMS.POST", path.name, "REJECTED", None, 0, f"{e}; whole file rejected")
            continue
        seen, dupes, loaded = set(), 0, 0
        with cards.cursor() as cur:
            for r in rows:
                ref = r["TXN_REF"].strip()
                if ref in seen:
                    dupes += 1
                    continue
                seen.add(ref)
                when = dt.datetime.strptime(r["TXN_DATE"] + r["TXN_TIME"], "%Y%m%d%H%M%S")
                name = r["MERCHANT_NAME"].strip()
                mid = match_merchant(aliases, name)
                if mid is None:
                    unmapped[name] = unmapped.get(name, 0) + 1
                kind = TXN_CODE.get(r["TXN_CODE"], r["TXN_CODE"])
                foreign = r["TXN_CCY"] != r["BILL_CCY"]
                cur.execute(
                    "INSERT INTO card_transaction (txn_id, card_ref, customer_ref, txn_datetime, posted_date, amount_lkr, "
                    "txn_type, mcc, merchant_name_raw, merchant_id, terminal_city, channel, currency, original_amount, "
                    "day_of_week, is_visit, source_file) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s) "
                    "ON CONFLICT (txn_id) DO NOTHING",
                    (ref, vault.ref("card", r["PAN"]), vault.ref("customer", card_owner(cards, vault, r["PAN"])), when,
                     dt.datetime.strptime(r["POST_DATE"], "%Y%m%d").date(), int(r["BILL_AMT"]) / 100, kind, r["MCC"], name,
                     mid, r["MERCHANT_CITY"].strip() or None, ENTRY_MODE.get(r["POS_ENTRY_MODE"], r["POS_ENTRY_MODE"]),
                     CURRENCY.get(r["TXN_CCY"], r["TXN_CCY"]) if foreign else None,
                     int(r["TXN_AMT"]) / 100 if foreign else None, DAYS[when.weekday()], kind == "PURCHASE", path.name))
                loaded += cur.rowcount
        report = f"{dupes} duplicate TXN_REF dropped" if dupes else ""
        log_load(cards, "CMS.POST", path.name, digest, len(rows), loaded, "LOADED", report)
        files += 1
    if files:
        rep.add("CMS.POST", f"{files} posting files", "LOADED", None, None, "PAN pseudonymised; codes decoded")
    if unmapped:
        top = sorted(unmapped.items(), key=lambda kv: -kv[1])[:5]
        rep.add("CMS.POST", "merchant mapping", "REPORT", None, None,
                "unmapped merchant names for the alias owners: " + ", ".join(f"{k} ({v})" for k, v in top))
    with cards.cursor() as cur:                    # 13 months kept
        cur.execute("DELETE FROM card_transaction WHERE posted_date < CURRENT_DATE - INTERVAL '13 months'")


_OWNERS = {}


def card_owner(cards, vault, pan: str) -> str:
    """The CIF a PAN belongs to, from the card master (the posting file carries the PAN only)."""
    if not _OWNERS:
        path = latest("cms/CMS_CARDMAST_*.txt")
        _OWNERS.update({r["PAN"]: r["CIF_NO"] for r in read_cms_master(path)[1]} if path else {})
    if pan not in _OWNERS:
        raise RuntimeError("a posted transaction's card is not in the card master")
    return _OWNERS[pan]


# ---------------------------------------------------------------- marketing platform → marketing.promotion + promotion_tier

def load_promotions(marketing, rep):
    data, call = api_get("/marketing/v1/promotions", RAW / "api/marketing/v1/promotions.json")
    keep_p, keep_t, changed, rejected = [], [], 0, []
    for p in data["promotions"]:
        if not p.get("tiers"):
            rejected.append(f"{p['promo_id']}: no tiers")
            continue
        if p["valid_to"] <= p["valid_from"]:
            rejected.append(f"{p['promo_id']}: valid_to is not after valid_from")
            continue
        days = "[" + ", ".join(p["days_of_week"]) + "]"
        accepted = "; ".join(f"{t['network']} {t['tier']} {t['card_type']}" for t in p["tiers"])
        changed += upsert(marketing, "promotion", "promotion_id", {
            "promotion_id": p["promo_id"], "merchant_id": p["merchant_ids"][0], "merchant_brand": p["merchant_brand"],
            "merchant_ids": "[" + ", ".join(p["merchant_ids"]) + "]", "mcc": p.get("mcc"), "days_of_week": days,
            "valid_from": p["valid_from"], "valid_to": p["valid_to"], "channel": p["channel"], "funded_by": p["funded_by"],
            "terms_text": p.get("terms_text"),
            "source_call": call},
            ["merchant_id", "merchant_brand", "merchant_ids", "mcc", "days_of_week", "valid_from", "valid_to", "channel",
             "funded_by", "terms_text"])
        keep_p.append(p["promo_id"])
        for t in p["tiers"]:
            tid = f"{p['promo_id']}|{t['network']}|{t['tier']}|{t['card_type']}"
            keep_t.append(tid)
            what = (f"{t['discount_pct']:g}% off" if t.get("discount_pct") is not None
                    else f"{lkr(t['max_discount_per_bill_lkr'])} off" if t.get("max_discount_per_bill_lkr") else "the offer")
            parts = [what]
            if t.get("min_bill_lkr"):
                parts.append(f"minimum bill {lkr(t['min_bill_lkr'])}")
            if t.get("max_discount_per_bill_lkr") and t.get("discount_pct") is not None:
                parts.append(f"at most {lkr(t['max_discount_per_bill_lkr'])} off a bill")
            changed += upsert(marketing, "promotion_tier", "tier_id", {
                "tier_id": tid, "promotion_id": p["promo_id"], "network": t["network"], "tier": t["tier"],
                "card_type": t["card_type"], "discount_pct": t.get("discount_pct"), "min_bill_lkr": t.get("min_bill_lkr"),
                "max_discount_per_bill_lkr": t.get("max_discount_per_bill_lkr"),
                "source_call": call},
                ["promotion_id", "network", "tier", "card_type", "discount_pct", "min_bill_lkr", "max_discount_per_bill_lkr"])
    removed = remove_missing(marketing, "promotion_tier", "tier_id", keep_t)
    removed += remove_missing(marketing, "promotion", "promotion_id", keep_p)
    log_load(marketing, "MKT.PROMO", call, None, len(data["promotions"]), changed, "LOADED", "; ".join(rejected))
    rep.add("MKT.PROMO", call, "LOADED", len(data["promotions"]), changed + removed,
            "; ".join(rejected) or f"{len(keep_p)} promotions, {len(keep_t)} tiers")


# ---------------------------------------------------------------- offer history (written by the offer workflow)

def record_offer(o: dict) -> dict:
    """Upserts one offer, or its outcome. The workflow sends pseudonyms only (promo_id / product_code accepted too)."""
    o = dict(o)
    o.setdefault("promotion_id", o.get("promo_id"))
    o.setdefault("product_id", o.get("product_code"))
    for k in ["offer_id", "run_id", "customer_ref", "promotion_id", "offer_type", "channel", "sent_at", "outcome"]:
        if not o.get(k):
            raise ValueError(f"{k} is required")
    if not re.fullmatch(r"R-[0-9A-Z]+", o["customer_ref"]):
        raise ValueError("customer_ref must be a pseudonym (R-xxxx)")
    with connect("marketing_curated") as db:
        upsert(db, "offer_history", "offer_id", {
            "offer_id": o["offer_id"], "run_id": o["run_id"], "customer_ref": o["customer_ref"],
            "promotion_id": o["promotion_id"], "offer_type": o["offer_type"], "product_id": o.get("product_id"),
            "channel": o["channel"], "sent_at": o["sent_at"], "outcome": o["outcome"],
            "control_group": bool(o.get("control_group", False))},
            ["run_id", "customer_ref", "promotion_id", "offer_type", "product_id", "channel", "sent_at", "outcome",
             "control_group"])
        db.commit()
    return {"offerId": o["offer_id"]}


# ---------------------------------------------------------------- one run

LOCK = threading.RLock()   # re-entrant: demo_reset() holds it around a run
LAST = {"status": "No load has run yet"}


def run_once() -> dict:
    with LOCK:
        rep = Report()
        vault = Vault()
        cards, marketing, core = connect("cards_curated"), connect("marketing_curated"), connect("core_curated")
        lending = connect("lending_curated")
        try:
            codes, accounts, rates = Codes(), finacle_accounts(), interest_rates()
            for name, step in [
                ("Finacle customers (CMG)", lambda: load_cmg(core, vault, codes, rep)),
                ("cards (CMS products, aliases, card master, postings)", lambda: cards_steps(cards, vault, rep)),
                ("marketing (promotions)", lambda: load_promotions(marketing, rep)),
                ("Finacle accounts (GAM, HTD, TAM, SIMT)", lambda: (load_gam(core, vault, codes, accounts, rep),
                                                                  load_htd(core, vault, codes, accounts, rep),
                                                                  load_tam(core, vault, accounts, rates, rep),
                                                                  load_simt(core, vault, codes, accounts, rep))),
                ("lending (Finacle LDT, LAM; LOS)", lambda: lending_steps(lending, vault, codes, accounts, rates, rep)),
            ]:
                try:
                    step()
                    vault.commit()
                    for db in (cards, marketing, core, lending):
                        db.commit()
                except Exception as e:
                    for db in (cards, marketing, core, lending):
                        db.rollback()
                    vault.db.rollback()
                    rep.add(name, "-", "FAILED", report=str(e))
                    traceback.print_exc()
        finally:
            for db in (cards, marketing, core, lending, vault.db):
                db.close()
        LAST.clear()
        LAST.update(rep.as_dict())
        return LAST


def cards_steps(cards, vault, rep):
    products = load_products(cards, rep)
    aliases = load_aliases(cards, rep)
    if aliases is None:
        raise RuntimeError("merchant aliases rejected: card transactions are not loaded until they are fixed")
    compiled, brands = aliases
    load_cardmast(cards, vault, products, rep)
    load_posted(cards, vault, compiled, rep)


def print_report(r: dict):
    for s in r.get("sources", []):
        if s["status"] == "LOADED" and s["source"] in ("CMS.POST", "FIN.HTD") and s["rowsIn"] is not None:
            continue
        print(f"  {s['source']:<8} {s['status']:<9} {s['file']:<44} {s['rowsIn'] if s['rowsIn'] is not None else '':>5} "
              f"{s['rowsLoaded'] if s['rowsLoaded'] is not None else '':>5}  {s['report']}")


# ---------------------------------------------------------------- demo reset

# What the demo writes to the curated layer: the offers the workflows record (offer_history) and, through the
# bank's source systems, the promotions marketing publishes. A reset clears the first and re-curates, so the
# curated layer matches the source data again (the source data itself is never touched).
DEMO_TABLES = {"promotion": "promotion_id", "promotion_tier": "tier_id", "offer_history": "offer_id"}
MARKETING_CONNECTOR = Path(os.environ.get("MARKETING_CONNECTOR_TOML",
                                          HERE.parent / "context_engine" / "local" / "marketing-connector.toml"))


def demo_keys(db) -> set:
    """The engine's record ids of the marketing rows the demo can add: '<table>:<key>'."""
    keys = set()
    with db.cursor() as cur:
        for table, key in DEMO_TABLES.items():
            cur.execute(f"SELECT {key} FROM {table}")
            keys |= {f"{table}:{r[0]}" for r in cur.fetchall()}
    return keys


def engine_delete(record_ids: list) -> dict:
    """Removes these marketing records from the Context Engine, as the marketing connector would.

    The connector publishes deletes itself, but versions its upserts with updated_at read as UTC, which puts them
    hours ahead of a delete stamped now (the curated DB's local time zone, +05:30 here): the engine then keeps the
    record. These deletes are versioned on the same local clock, a second ahead, so they win. Sent with the
    connector's own token, so the source sees them as its own."""
    if not record_ids:
        return {"deleted": 0}
    if not MARKETING_CONNECTOR.exists():
        return {"deleted": 0, "skipped": f"no connector settings at {MARKETING_CONNECTOR}"}
    import tomllib
    cfg = tomllib.loads(MARKETING_CONNECTOR.read_text())["engine"]
    local_now = dt.datetime.now().replace(tzinfo=dt.timezone.utc)          # local wall clock, read as UTC
    version = str(int(local_now.timestamp() * 1000) + 1000)
    observed = dt.datetime.now(dt.timezone.utc).isoformat()
    records = [{"sourceRecordId": r, "collection": r.split(":", 1)[0], "sourceVersion": version, "sourceObservedAt": observed,
                "audience": cfg["audience"], "idempotencyKey": f"demo-reset-{version}-{hashlib.sha1(r.encode()).hexdigest()[:16]}"}
               for r in record_ids]
    req = urllib.request.Request(f"{cfg['baseUrl'].rstrip('/')}/v1/sources/{cfg['sourceId']}/ingestions/batch",
                                 json.dumps({"schemaVersion": "1", "operation": "delete", "records": records}).encode(),
                                 {"Content-Type": "application/json", "Authorization": "Bearer " + cfg["token"]})
    with urllib.request.urlopen(req, timeout=30) as r:
        results = json.load(r).get("results", [])
    return {"deleted": sum(1 for x in results if x.get("status") == "accepted"), "results": len(results)}


def demo_reset() -> dict:
    """Back to the source data: clears the offer history, re-curates (the bank's sources have just been reset),
    and removes from the Context Engine every marketing record that is no longer in the curated layer."""
    with LOCK:
        with connect("marketing_curated") as db:
            before = demo_keys(db)
            with db.cursor() as cur:
                cur.execute("DELETE FROM offer_history")
                cleared = cur.rowcount
            db.commit()
        report = run_once()
        with connect("marketing_curated") as db:
            after = demo_keys(db)
    gone = sorted(before - after)
    try:
        engine = engine_delete(gone)
    except Exception as e:
        engine = {"deleted": 0, "error": str(e)}
    return {"offerHistoryCleared": cleared, "removed": gone, "contextEngine": engine,
            "curated": [s for s in report["sources"] if s["status"] != "LOADED" or s["rowsLoaded"]]}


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
            self._send(200, {"status": "UP", "service": "curated_layers"})
        elif self.path == "/status":
            self._send(200, LAST)
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):
        try:
            if self.path == "/curate":
                self._send(200, run_once())
            elif self.path == "/demo-reset":
                self._send(200, demo_reset())
            elif self.path == "/offer-history":
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
                self._send(200, record_offer(body))
            else:
                self._send(404, {"error": "not found"})
        except ValueError as e:
            self._send(400, {"error": str(e)})
        except Exception as e:
            self._send(500, {"error": str(e)})

    def log_message(self, *args):
        pass


def serve():
    port, every = int(os.environ.get("CURATE_PORT", "8095")), int(os.environ.get("CURATE_EVERY", "30"))

    def loop():
        while True:
            try:
                r = run_once()
                if any(s["status"] != "LOADED" or (s["rowsLoaded"] or 0) > 0 for s in r["sources"]):
                    print(time.strftime("%H:%M:%S"), "load:")
                    print_report(r)
            except Exception as e:
                print("load failed:", e)
            time.sleep(every)

    threading.Thread(target=loop, daemon=True).start()
    print(f"curated_layers on http://127.0.0.1:{port} (raw: {RAW}; loading every {every}s)")
    ThreadingHTTPServer((os.environ.get("BIND_HOST", "127.0.0.1"), port), Handler).serve_forever()


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "once"
    if cmd == "serve":
        serve()
    else:
        print_report(run_once())
