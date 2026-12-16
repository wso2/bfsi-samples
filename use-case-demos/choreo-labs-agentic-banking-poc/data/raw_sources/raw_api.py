#!/usr/bin/env python3
"""The source systems' APIs in the design, serving the raw responses under ../raw/api:

    GET /cms/v1/products              S3  the card management system's product catalog (also at /cards/v1/products)
    GET /los/v1/applications              the loan origination system's applications
    GET /marketing/v1/promotions      S4  the promotions platform: only PUBLISHED promotions
    GET /crm/v1/consents/{cif}        S6  the CRM consent register (read live by the offer workflow, never stored)
    GET /source/{table}               the source systems' latest records, for the team dashboards to show:
                                      customers, accounts, fixed_deposits, standing_orders (core banking),
                                      loans, loan_applications, loan_repayments (lending), card_products,
                                      promotions, built from the Finacle extracts (raw/finacle, decoded with
                                      FIN_RCT) and the CMS / LOS APIs. NIC and phone are masked; nothing is written.
    GET /source/raw/{system}/{table}  a raw extract's own columns and rows: finacle/<TABLE> (CMG, GAM, ...),
                                      cms/cardmast. NIC, phone and card numbers masked.

A promotion counts as published once marketing publishes it in the demo ("Introduce this promotion"), which
the mock bank records (GET {BANK_URL}/promotions/notices). Until then the promotions platform holds it as a
draft and does not return it, so the new offer travels raw → curated → Context Engine during the demo.
If the mock bank can't be reached, every promotion is returned.

    python3 raw_api.py        (RAW_API_PORT 8096, BANK_URL http://localhost:8081)
"""
import json
import os
import re
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

API = (Path(__file__).resolve().parent.parent / "raw" / "api").resolve()
BANK_URL = os.environ.get("BANK_URL", "http://localhost:8081")


def published_notices():
    try:
        with urllib.request.urlopen(BANK_URL + "/promotions/notices", timeout=3) as r:
            return json.load(r)
    except Exception:
        return None


# ---------- Promotions marketing writes on its dashboard (New promotion) ----------
# Those exist only in the mock bank, as a notice: merchant, month and the terms text. The promotions platform
# would hold them structured, so build that record from the terms (the dashboard's drafts share one wording:
# "<merchant> – 20% off ... every Saturday ... with Nova Platinum or Nova Infinite credit cards. Minimum bill
# LKR 10,000. Maximum discount LKR 3,000 ... Valid from 1st to 31st December 2026.").
ALIASES = API.parent / "reference" / "merchant_aliases.csv"
MCC = {"SUPERMARKET": "5411", "CONVENIENCE": "5499", "FOOD_DELIVERY": "5812", "HOTEL_DINING": "7011",
       "RIDE_HAILING": "4121", "FASHION": "5651", "TELECOM": "4814", "FUEL": "5541",
       "HOME_IMPROVEMENT": "5211", "HARDWARE": "5251"}
DAYS = {"monday": "MON", "tuesday": "TUE", "wednesday": "WED", "thursday": "THU", "friday": "FRI",
        "saturday": "SAT", "sunday": "SUN"}
MONTHS = {m: i for i, m in enumerate(["january", "february", "march", "april", "may", "june", "july",
                                      "august", "september", "october", "november", "december"], 1)}
TIERS = "CLASSIC|GOLD|PLATINUM|INFINITE|SIGNATURE|WORLD|TITANIUM"


def merchant_of(name):
    """(merchant_id, brand, category) whose brand the notice's merchant name starts with (longest brand wins)."""
    best = None
    for line in ALIASES.read_text().splitlines()[1:]:
        _, mid, brand, category, *_ = line.split(",")
        if name.lower().startswith(brand.lower()) and (best is None or len(brand) > len(best[1])):
            best = (mid, brand, category)
    return best or ("M-" + re.sub(r"[^A-Z0-9]+", "-", name.upper()).strip("-"), name, "")


def lkr(text, label):
    m = re.search(label + r"[^0-9]{0,20}LKR\s*([\d,]+)", text, re.I)
    return float(m[1].replace(",", "")) if m else None


def promotion_from_notice(n):
    text = n["text"]
    mid, brand, category = merchant_of(n["merchant"])
    low = text.lower()
    days = [code for day, code in DAYS.items() if day in low]
    if "every day" in low or "daily" in low or not days:
        days = list(DAYS.values())
    pct = re.search(r"(\d+(?:\.\d+)?)\s*%\s*(?:off|cashback|back)", text, re.I)
    card_type = "DEBIT" if re.search(r"\bdebit\b", low) and not re.search(r"\bcredit\b", low) else "CREDIT"
    tiers, network = [], None
    pairs = re.findall(r"(?:(Nova|Orbit|Lumen)\s+)?(" + TIERS + r")\b", text, re.I)
    any_card = re.search(r"\bany\s+((?:Nova|Orbit|Lumen)(?:\s*(?:,|or|and)\s*(?:Nova|Orbit|Lumen))*)", text, re.I)
    if not pairs and any_card:   # "any Nova or Orbit credit card": every tier on those networks
        pairs = [(net, tier) for net in re.findall(r"Nova|Orbit|Lumen", any_card[1], re.I)
                 for tier in ("CLASSIC", "GOLD", "PLATINUM", "INFINITE" if net.lower() == "nova" else "WORLD")]
    for net, tier in pairs:
        network = (net or network or "NOVA").upper()
        tiers.append({"network": network, "tier": tier.upper(), "card_type": card_type,
                      "discount_pct": float(pct[1]) if pct else None,
                      "min_bill_lkr": lkr(text, r"(?:minimum (?:bill|order|spend)|(?:orders|bills|spend) (?:above|over))"),
                      "max_discount_per_bill_lkr": lkr(text, r"maximum (?:discount|cashback)")})
    # "Valid from 1st to 31st December 2026" / "1st to 31st December 2026"; else the notice's month.
    v = re.search(r"(\d{1,2})(?:st|nd|rd|th)?\s+to\s+(\d{1,2})(?:st|nd|rd|th)?\s+([A-Za-z]+)\s+(\d{4})", text)
    # "Valid from 15th November 2026 to 15th January 2027": a range across months.
    w = re.search(r"(\d{1,2})(?:st|nd|rd|th)?\s+([A-Za-z]+)\s+(\d{4})\s+to\s+(\d{1,2})(?:st|nd|rd|th)?\s+([A-Za-z]+)\s+(\d{4})", text)
    if w and w[2].lower() in MONTHS and w[5].lower() in MONTHS:
        valid_from = f"{int(w[3])}-{MONTHS[w[2].lower()]:02d}-{int(w[1]):02d}"
        valid_to = f"{int(w[6])}-{MONTHS[w[5].lower()]:02d}-{int(w[4]):02d}"
    elif v and v[3].lower() in MONTHS:
        mon, year = MONTHS[v[3].lower()], int(v[4])
        valid_from, valid_to = f"{year}-{mon:02d}-{int(v[1]):02d}", f"{year}-{mon:02d}-{int(v[2]):02d}"
    else:
        mname, year = (n.get("month") or "January 2026").split()[:2]
        mon = MONTHS.get(mname.lower(), 1)
        valid_from, valid_to = f"{year}-{mon:02d}-01", f"{year}-{mon:02d}-28"
    online = category == "FOOD_DELIVERY" or any(w in low for w in ("delivery", "online", "app order"))
    return {"promo_id": n["promoId"], "merchant_brand": brand, "merchant_ids": [mid], "mcc": MCC.get(category, ""),
            "days_of_week": days, "valid_from": valid_from, "valid_to": valid_to,
            "channel": "ONLINE" if online else "IN_STORE", "funded_by": "PARTNER", "terms_text": text,
            "tiers": tiers}


# ---------- The source systems' records, for the team dashboards ----------
# Each table is built from the source systems' own files (Finacle extracts, CMS files, the LOS/CMS APIs), decoded
# with Finacle's reference code table (RCT), in the dashboards' column names. Dates ISO, amounts in LKR.
RAW = API.parent


def mask_tail(value, keep):
    v = str(value or "")
    return "•" * max(0, len(v) - keep) + v[-keep:] if v else v


def latest(pattern):
    files = sorted(RAW.glob(pattern))
    return files[-1] if files else None


def read_finacle(path):
    """A Finacle extract (H header, C columns, D rows, T trailer) → (columns, rows), deleted rows (DEL_FLG Y) left out."""
    lines = path.read_text().splitlines()
    cols = next((l.split("|")[1:] for l in lines if l.startswith("C|")), [])
    rows = [dict(zip(cols, l.split("|")[1:])) for l in lines if l.startswith("D|")]
    return cols, [r for r in rows if r.get("DEL_FLG", "N") != "Y"]


def finacle(table):
    """The latest extract of a Finacle table: (relative file name, rows); (None, []) when there is none."""
    path = latest(f"finacle/FIN_{table}_*.dat")
    return (str(path.relative_to(RAW)), read_finacle(path)[1]) if path else (None, [])


def iso(v):
    """Finacle DD-MM-YYYY → YYYY-MM-DD."""
    return f"{v[6:10]}-{v[3:5]}-{v[0:2]}" if v and len(v) >= 10 else (v or "")


def money(v):
    return f"{float(v):.2f}" if v not in (None, "") else ""


class Codes:
    def __init__(self):
        self.rows = {(r["REF_REC_TYPE"], r["REF_CODE"]): r for r in finacle("RCT")[1]}

    def desc(self, kind, code):
        r = self.rows.get((kind, code))
        return r["REF_DESC"] if r else (code or "")

    def attr(self, kind, code, n):
        r = self.rows.get((kind, code))
        return r.get(f"REF_ATTR{n}", "") if r else ""


def files(*names):
    return ", ".join(n for n in names if n)


def customers():
    codes, (f, rows) = Codes(), finacle("CMG")
    out = [{"cif": r["CIF_ID"], "name": r["CUST_NAME"].title(), "nic": r["NAT_ID_CARD_NUM"],
            "phone": r["CUST_COMMU_PHONE_NUM_1"], "segment": codes.desc("SEGMENT", r["SEGMENTATION_CLASS"]),
            "customer_since": iso(r["CUST_OPN_DATE"]), "birth_year": iso(r["CUST_DOB"])[:4],
            "city": codes.desc("CITY", r["CUST_COMMU_CITY_CODE"]).upper(),
            "income_band": codes.desc("INCOME_SLAB", r["CUST_INCOME_SLAB"]) if r["CUST_INCOME_SLAB"] else "",
            "status": {"ACT": "ACTIVE", "DOR": "DORMANT", "CLS": "CLOSED"}.get(r["CUST_STAT_CODE"], r["CUST_STAT_CODE"])}
           for r in rows]
    return files(f, "FIN_RCT"), out


def acct_status(r):
    return "CLOSED" if r["ACCT_CLS_FLG"] == "Y" else ("FROZEN" if r["FREZ_CODE"] else "ACTIVE")


def accounts():
    codes, (f, rows) = Codes(), finacle("GAM")
    out = [{"account_number": r["FORACID"], "cif": r["CIF_ID"],
            "account_type": codes.attr("SCHEME", r["SCHM_CODE"], 1) or "SAVINGS", "currency": r["ACCT_CRNCY_CODE"],
            "balance_lkr": money(r["CLR_BAL_AMT"]), "opened_on": iso(r["ACCT_OPN_DATE"]), "status": acct_status(r)}
           for r in rows if r["SCHM_TYPE"] == "SBA"]
    return f, out


def rates():
    f, rows = finacle("ITC")
    return f, {r["ENTITY_ID"]: round(float(r["BASE_PCNT"] or 0) + float(r["PREF_PCNT"] or 0), 2) for r in rows}


def fixed_deposits():
    gf, gam = finacle("GAM")
    gam = {r["ACID"]: r for r in gam}
    (f, rows), (itf, rate) = finacle("TAM"), rates()
    out = []
    for r in rows:
        a, pay = gam.get(r["ACID"], {}), gam.get(r["REPAYMENT_ACID"], {})
        out.append({"fd_number": a.get("FORACID", r["ACID"]), "cif": a.get("CIF_ID", ""),
                    "principal_lkr": money(r["DEPOSIT_AMOUNT"]), "rate_pct": rate.get(r["ACID"], ""),
                    "term_months": r["DEPOSIT_PERIOD_MTHS"], "start_date": iso(r["OPEN_EFFECTIVE_DATE"]),
                    "maturity_date": iso(r["MATURITY_DATE"]), "maturity_amount_lkr": money(r["MATURITY_AMOUNT"]),
                    "maturity_instruction": "RENEW" if r["AUTO_RENEWAL_FLG"] == "Y" else "CREDIT_TO_ACCOUNT",
                    "payout_account_number": pay.get("FORACID", "")})
    return files(f, gf, itf), out


def standing_orders():
    codes, (f, rows), (gf, gam) = Codes(), finacle("SIMT"), finacle("GAM")
    gam = {r["ACID"]: r for r in gam}
    out = [{"standing_order_id": f"SO-{r['SI_SRL_NUM']}", "cif": r["CIF_ID"],
            "account_number": gam.get(r["DR_ACID"], {}).get("FORACID", r["DR_ACID"]), "payee_name": r["CR_ACCT_NAME"],
            "payee_group": codes.desc("SI_PURPOSE", r["PURPOSE_CODE"]), "amount_lkr": money(r["AMOUNT"]),
            "frequency": {"M": "MONTHLY", "W": "WEEKLY", "Q": "QUARTERLY", "Y": "YEARLY"}.get(r["SI_FREQ_TYPE"], r["SI_FREQ_TYPE"]),
            "next_date": iso(r["NEXT_EXEC_DATE"])} for r in rows]
    return files(f, gf), out


def ldt_paid(r):
    """The date an instalment demand was paid, when the adjusted amount covers it; else ''."""
    return iso(r["LAST_ADJ_DATE"]) if float(r["TOT_ADJ_AMT"] or 0) >= float(r["DMD_AMT"] or 0) else ""


def business_date(table):
    path = latest(f"finacle/FIN_{table}_*.dat")
    head = path.read_text().split("\n", 1)[0].split("|") if path else []
    return f"{head[2][4:8]}-{head[2][2:4]}-{head[2][0:2]}" if len(head) > 2 else ""


def loans():
    codes, (f, rows), (gf, gam), (itf, rate) = Codes(), finacle("LAM"), finacle("GAM"), rates()
    gam = {r["ACID"]: r for r in gam}
    lf, flows = finacle("LRS")
    flows = {r["ACID"]: r for r in flows}
    cf, colls = finacle("COLMST")
    colls = {r["ACID"]: r for r in colls}
    df, demands = finacle("LDT")
    snap = business_date("LAM")
    unpaid = {r["ACID"] for r in demands if not ldt_paid(r) and iso(r["DMD_DATE"]) < snap}
    out = []
    for r in rows:
        a = gam.get(r["ACID"], {})
        scheme = a.get("SCHM_CODE", "")
        status = "CLOSED" if a.get("ACCT_CLS_FLG") == "Y" else ("IN_ARREARS" if r["ACID"] in unpaid else "ACTIVE")
        out.append({"loan_account_number": a.get("FORACID", r["ACID"]), "cif": a.get("CIF_ID", ""),
                    "product_code": codes.attr("SCHEME", scheme, 2) or scheme,
                    "product_type": codes.attr("SCHEME", scheme, 1), "principal_lkr": money(r["DIS_AMT"]),
                    "outstanding_lkr": money(abs(float(a["CLR_BAL_AMT"]))) if a.get("CLR_BAL_AMT") else "",
                    "rate_pct": rate.get(r["ACID"], ""), "term_months": r["REP_PERD_MTHS"],
                    "start_date": iso(r["DIS_SHDL_DATE"]), "maturity_date": iso(r["EI_PERD_END_DATE"]),
                    "monthly_instalment_lkr": money(flows.get(r["ACID"], {}).get("FLOW_AMT")),
                    "collateral": colls.get(r["ACID"], {}).get("COLL_DESC", ""), "status": status})
    return files(f, gf, lf, itf, cf, df), out


def loan_repayments():
    (f, rows), (gf, gam) = finacle("LDT"), finacle("GAM")
    gam = {r["ACID"]: r for r in gam}
    out = [{"loan_account_number": gam.get(r["ACID"], {}).get("FORACID", r["ACID"]),
            "cif": gam.get(r["ACID"], {}).get("CIF_ID", ""), "instalment_no": r["SHDL_NUM"],
            "due_date": iso(r["DMD_DATE"]), "amount_lkr": money(r["DMD_AMT"]), "paid_lkr": money(r["TOT_ADJ_AMT"]),
            "paid_date": ldt_paid(r)} for r in rows]
    return files(f, gf), out


LOS_STATUS = {"SUBMITTED": "SUBMITTED", "CREDIT_REVIEW": "IN_REVIEW", "APPROVED": "APPROVED", "REJECTED": "DECLINED"}
LOS_CHANNEL = {"BRN": "BRANCH", "MAPP": "MOBILE_APP", "WEB": "WEB"}


def loan_applications():
    data = json.loads((API / "los/v1/applications.json").read_text())
    out = []
    for a in data["applications"]:
        d = a.get("decision") or {}
        out.append({"application_number": a["applicationNumber"], "cif": a["cifId"], "product_type": a["productType"],
                    "amount_lkr": money((a.get("requestedAmount") or {}).get("amount")), "purpose": a.get("purpose") or "",
                    "applied_on": a["applicationDate"], "channel": LOS_CHANNEL.get(a["channelCode"], a["channelCode"]),
                    "status": LOS_STATUS.get(a["stage"], a["stage"]),
                    "decided_on": d.get("date", ""), "decision_note": d.get("reason", "")})
    return "api/los/v1/applications.json", out


def card_products():
    data = json.loads((API / "cms/v1/products.json").read_text())
    out = [{"product_code": p["productCode"], "cms_product_code": p.get("cmsProductCode", ""), "name": p["name"],
            "network": p["network"], "tier": p["tier"], "card_type": p["cardType"],
            "annual_fee_lkr": (p.get("annualFee") or {}).get("amount"),
            "min_monthly_income_lkr": (p.get("minMonthlyIncome") or {}).get("amount"),
            "active_from": p.get("activeFrom"), "active_to": p.get("activeTo")} for p in data["products"]]
    return "api/cms/v1/products.json", out


SOURCES = {"customers": customers, "accounts": accounts, "fixed_deposits": fixed_deposits,
           "standing_orders": standing_orders, "loans": loans, "loan_applications": loan_applications,
           "loan_repayments": loan_repayments, "card_products": card_products,
           "promotions": lambda: ("api/marketing/v1/promotions (published)", promotions()["promotions"])}


def source_rows(table):
    """A source table as {file, columns, rows}; None for an unknown table."""
    build = SOURCES.get(table)
    if build is None:
        return None
    file, rows = build()
    for r in rows:                      # personal data the dashboards don't need in full
        if "nic" in r:
            r["nic"] = mask_tail(r["nic"], 4)
        if "phone" in r:
            r["phone"] = mask_tail(r["phone"], 3)
    return {"file": file, "columns": list(rows[0]) if rows else [], "rows": rows}


# What a source system sends, as it sends it: a Finacle extract's or the CMS card master's own columns and rows
# (the latest file). NIC, phone and card numbers are masked as above.
RAW_MASK = {"NAT_ID_CARD_NUM": 4, "CUST_COMMU_PHONE_NUM_1": 3, "PAN": 4}


def raw_rows(system, table):
    table = table.upper()
    if system == "finacle":
        path = latest(f"finacle/FIN_{table}_*.dat")
        if path is None:
            return None
        lines = path.read_text().splitlines()
        cols = next((l.split("|")[1:] for l in lines if l.startswith("C|")), [])
        rows = [dict(zip(cols, l.split("|")[1:])) for l in lines if l.startswith("D|")]
    elif system == "cms" and table == "CARDMAST":
        path = latest("cms/CMS_CARDMAST_*.txt")
        if path is None:
            return None
        lines = [l for l in path.read_text().splitlines() if l and not l.startswith(("HDR|", "TRL|"))]
        cols = lines[0].split("|") if lines else []
        rows = [dict(zip(cols, l.split("|"))) for l in lines[1:]]
    else:
        return None
    for r in rows:
        for col, keep in RAW_MASK.items():
            if r.get(col):
                r[col] = mask_tail(r[col], keep)
    return {"file": str(path.relative_to(RAW)), "columns": cols, "rows": rows}


def promotions():
    data = json.loads((API / "marketing/v1/promotions.json").read_text())
    notices = published_notices()
    if notices is not None:
        live = {n["promoId"] for n in notices}
        known = {p["promo_id"] for p in data["promotions"]}
        data["promotions"] = [p for p in data["promotions"] if p["promo_id"] in live]
        data["promotions"] += [promotion_from_notice(n) for n in notices if n["promoId"] not in known]
    return data


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body):
        data = json.dumps(body, indent=2).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Access-Control-Allow-Origin", "*")     # the team dashboards read /source from the browser
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = self.path.split("?")[0]
        if path in ("/cms/v1/products", "/cards/v1/products"):     # /cards/v1: the older path, same catalogue
            return self._send(200, json.loads((API / "cms/v1/products.json").read_text()))
        if path == "/los/v1/applications":
            return self._send(200, json.loads((API / "los/v1/applications.json").read_text()))
        if path == "/marketing/v1/promotions":
            return self._send(200, promotions())
        m = re.fullmatch(r"/source/raw/([a-z]+)/([A-Za-z]+)", path)
        if m:
            data = raw_rows(m[1], m[2])
            return self._send(200, data) if data is not None else self._send(404, {"error": "unknown raw table"})
        m = re.fullmatch(r"/source/([a-z_]+)", path)
        if m:
            data = source_rows(m[1])
            return self._send(200, data) if data is not None else self._send(404, {"error": "unknown table", "tables": sorted(SOURCES)})
        m = re.fullmatch(r"/crm/v1/consents/(C-\d+)", path)
        if m:
            f = API / f"crm/v1/consents/{m[1]}.json"
            return self._send(200, json.loads(f.read_text())) if f.exists() else self._send(404, {"error": "unknown cif"})
        if path == "/health":
            return self._send(200, {"status": "UP"})
        self._send(404, {"error": "not found"})

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(os.environ.get("RAW_API_PORT", "8096"))
    print(f"raw source APIs on http://127.0.0.1:{port} (CMS, LOS, S4, S6, /source; published promotions from {BANK_URL})")
    ThreadingHTTPServer((os.environ.get("BIND_HOST", "127.0.0.1"), port), Handler).serve_forever()
