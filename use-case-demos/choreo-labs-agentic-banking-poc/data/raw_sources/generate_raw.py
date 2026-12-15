#!/usr/bin/env python3
"""Generates the bank's raw source data for the demos, as the bank's source systems deliver it (DATA_SPEC_V2.md).

Each system in its own format and words, before any masking: real CIFs, full card numbers, names, NICs, phone
numbers, account numbers.

    raw/
      finacle/FIN_<TABLE>_<YYYYMMDD>.dat    Finacle core banking table extracts (pipe-delimited, H/C/D/T records):
                                            RCT CMG GAM TAM ITC SIMT LAM LRS LDT COLMST (business date), HTD (per tran date)
      cms/CMS_CARDMAST_<YYYYMMDD>.txt       card management system: card master (pipe-delimited, HDR/TRL)
      cms/CMS_POSTED_<YYYYMMDD>.txt         card management system: posted transactions, one file per posting day (fixed width)
      api/cms/v1/products.json              GET /cms/v1/products         card product catalogue
      api/los/v1/applications.json          GET /los/v1/applications     loan origination system
      api/marketing/v1/promotions.json      GET /marketing/v1/promotions promotions platform
      api/crm/v1/consents/<cif>.json        GET /crm/v1/consents/{cif}   CRM (read live, never stored)
      reference/merchant_aliases.csv        the bank's merchant alias reference

The people and their spending are the mock bank's demo story (bank/data_story.bal), so the raw data and the
running demo agree.

Run:  python3 generate_raw.py            (deterministic: the same files every time)
"""
import csv
import datetime as dt
import gzip
import hashlib
import io
import json
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent                      # curated_layers/
REPO = ROOT.parent                      # the repository root
RAW = ROOT / "raw"
MOCK = REPO / "bank"
SNAPSHOT = dt.date(2026, 11, 22)        # the "business date" of the full snapshots
STAMP = SNAPSHOT.strftime("%Y%m%d")


# ---------------------------------------------------------------- the demo story (from the mock bank)

def bal(name: str) -> str:
    return (MOCK / name).read_text()


def parse_customers(src: str) -> dict:
    out = {}
    for m in re.finditer(r'"(C-\d+)": \{customerId: "C-\d+", fullName: "([^"]+)", nic: "(\d+)", mobile: "([^"]+)", '
                         r'city: "([^"]+)", tenureYears: (\d+)\}', src):
        out[m[1]] = {"cif": m[1], "name": m[2], "nic": m[3], "phone": m[4], "city": m[5], "tenure": int(m[6])}
    return out


def parse_cards(src: str) -> dict:
    out = {}
    for m in re.finditer(r'"(C-\d+)": \{cardId: "([^"]+)", customerId: "C-\d+", nameOnCard: "[^"]+", maskedPan: "([^"]+)", '
                         r'network: "(\w+)", tier: "(\w+)", cardType: "(\w+)", creditLimit: (\d+), missedPayments12m: (\d+)\}', src):
        out[m[1]] = {"card_id": m[2], "pan_hint": m[3], "network": m[4], "tier": m[5], "card_type": m[6],
                     "credit_limit": int(m[7]), "missed": int(m[8])}
    return out


def parse_card_txns(src: str) -> list:
    rows, cust = [], None
    for line in src.splitlines():
        h = re.match(r'\s*"(C-\d+)": \[', line)
        if h:
            cust = h[1]
        t = re.search(r'tx\("([^"]+)", "([^"]+)", "([^"]+)", "([^"]+)", "([^"]+)", (\d+)\)', line)
        if t and cust:
            rows.append({"txn": t[1], "card_id": t[2], "date": t[3], "weekday": t[4], "merchant": t[5],
                         "amount": int(t[6]), "cif": cust})
    return rows


def parse_refs(src: str) -> dict:
    block = src[src.index("customerRefs"):]
    return dict(re.findall(r'"(C-\d+)": "(R-\w+)"', block[:block.index("};")]))


# The ten story customers (data_story.bal) and the 90-customer background population (data_population.bal,
# written by mock_bank/gen_population.py, which also holds every customer's pseudonym).
customers = parse_customers(bal("data_story.bal")) | parse_customers(bal("data_population.bal"))
cards = parse_cards(bal("data_story.bal")) | parse_cards(bal("data_population.bal"))
card_txns = parse_card_txns(bal("data_story.bal")) + parse_card_txns(bal("data_population.bal"))
refs = parse_refs(bal("data_population.bal"))
assert len(customers) == 100 and len(cards) == 100 and len(refs) == 100, "mock bank data not found"


def tukgo_orders() -> list:
    """Weekday TukGo Food orders, September to November: the food-delivery story the card system holds besides
    the mock bank's own purchases (lunch at the office, dinner at home), so a TukGo Food promotion finds customers
    who already qualify, one on another network, and regulars whose orders are below the minimum."""
    #        cif       area            weekdays (0=Mon)  hour range  amount range    every nth week skipped
    plan = [("C-2077", "RAJAGIRIYA",   (1, 3),           (12, 13),   (3200, 4400),   5),   # Dilani, office lunch
            ("C-5458", "COLOMBO 07",   (0, 2, 4),        (19, 21),   (4000, 6500),   4),   # Shanika, family dinner
            ("C-1042", "COLOMBO",      (0, 1, 3),        (12, 13),   (3100, 3900),   3),   # Kavin, lunch
            ("C-5672", "NUGEGODA",     (2,),             (19, 20),   (3100, 3600),   6),   # Priya, Wednesday dinner
            ("C-5233", "WELLAWATTE",   (1, 3),           (19, 21),   (3400, 4800),   5),   # Fathima, dinner (Orbit)
            ("C-5347", "BATTARAMULLA", (0, 2, 4),        (12, 13),   (1600, 2700),   4)]   # Arjun, small lunches
    out, start, end = [], dt.date(2026, 9, 1), dt.date(2026, 11, 20)
    for cif, area, days, (h0, h1), (lo, hi), skip in plan:
        day, week = start, 0
        while day <= end:
            if day.weekday() == 0:
                week += 1
            x = int(hashlib.sha256(f"tukgo{cif}{day}".encode()).hexdigest(), 16)
            if day.weekday() in days and week % skip != 0 and x % 7 != 0:      # a skipped week, a missed day now and then
                amount = lo + (x // 7) % (hi - lo + 1)
                amount = int(round(amount / 10) * 10)
                when = dt.datetime.combine(day, dt.time(h0 + x % (h1 - h0 + 1), (x // 13) % 60, (x // 97) % 60))
                out.append({"txn": f"PKM-{cif}-{day:%Y%m%d}", "card_id": cards[cif]["card_id"], "date": day.isoformat(),
                            "weekday": day.strftime("%A"), "merchant": f"TUKGO FOOD {area}", "amount": amount, "cif": cif,
                            "time": when})
            day += dt.timedelta(days=1)
    for d, amount in [(dt.date(2026, 9, 18), 2950), (dt.date(2026, 10, 9), 3150), (dt.date(2026, 11, 6), 3050)]:
        out.append({"txn": f"PKM-C-4410-{d:%Y%m%d}", "card_id": cards["C-4410"]["card_id"], "date": d.isoformat(),
                    "weekday": d.strftime("%A"), "merchant": "TUKGO FOOD PANADURA", "amount": amount, "cif": "C-4410",
                    "time": dt.datetime.combine(d, dt.time(20, 15))})                  # Nadeesha, once in a while
    return out


card_txns += tukgo_orders()

# What the mock bank doesn't hold, but the source systems do (stable demo values).
EXTRA = {
    #          segment          income band        opened (card)  utilisation
    "C-1042": ("MASS_AFFLUENT", "LKR_300K_500K", "2021-03-18", 42.50),
    "C-2077": ("AFFLUENT",      "LKR_500K_1M",   "2019-07-02", 18.20),
    "C-3301": ("MASS",          "LKR_100K_300K", "2025-10-11", 61.00),
    "C-4410": ("MASS",          "LKR_100K_300K", "2022-05-30", 35.75),
    "C-5120": ("MASS_AFFLUENT", "LKR_300K_500K", "2021-11-04", 27.40),
    "C-5233": ("MASS_AFFLUENT", "LKR_300K_500K", "2019-12-16", 22.10),
    "C-5347": ("MASS_AFFLUENT", "LKR_300K_500K", "2022-08-21", 30.00),
    "C-5458": ("PRIVATE",       "LKR_1M_PLUS",   "2016-02-09", 11.30),
    "C-5561": ("MASS_AFFLUENT", "LKR_300K_500K", "2024-11-25", 48.60),
    "C-5672": ("AFFLUENT",      "LKR_500K_1M",   "2018-09-14", 19.90),
}
POPULATION = json.loads((MOCK / "population_extra.json").read_text())
EXTRA |= {cif: (p["segment"], p["income"], p["opened"], p["utilisation"]) for cif, p in POPULATION.items()}

PRODUCTS = [  # S3: the mock bank's card catalog, with the fields the card system holds
    ("NOVA-CLASSIC-CR", "Nova Classic Credit", "NOVA", "CLASSIC", "CREDIT", 2500, 50000, "2019-01-01"),
    ("NOVA-GOLD-CR", "Nova Gold Credit", "NOVA", "GOLD", "CREDIT", 5000, 150000, "2019-01-01"),
    ("NOVA-PLAT-CR", "Nova Platinum Credit", "NOVA", "PLATINUM", "CREDIT", 12000, 250000, "2020-06-01"),
    ("NOVA-INF-CR", "Nova Infinite Credit", "NOVA", "INFINITE", "CREDIT", 35000, 400000, "2024-01-01"),
    ("ORB-GOLD-CR", "Orbit Gold Credit", "ORBIT", "GOLD", "CREDIT", 5000, 150000, "2019-01-01"),
    ("ORB-PLAT-CR", "Orbit Platinum Credit", "ORBIT", "PLATINUM", "CREDIT", 12000, 250000, "2020-06-01"),
]
PRODUCT_BY_KIND = {(p[2], p[3], p[4]): p[0] for p in PRODUCTS}

# Where each statement string is: MCC, terminal city (ISO 8583 DE43, 13 characters), channel.
MERCHANT_FACTS = [
    ("FRESHLANE EXPRESS", "5499", "CONTACTLESS"), ("FRESHLANE", "5411", "CONTACTLESS"), ("HOMEMART", "5411", "POS"),
    ("GREENBASKET", "5411", "POS"), ("TUKGO", "5812", "ECOM"), ("SWIFTRIDE", "4121", "ECOM"), ("PALMGROVE GRAND", "7011", "POS"),
    ("THREADLINE", "5651", "POS"), ("SIGNAL", "4814", "ECOM"), ("MERIDIAN", "5541", "POS"), ("ISLAND TILES", "5211", "POS"),
    ("HARDWARE", "5251", "POS"), ("BUILDING MATERIALS", "5211", "POS"),
]
CITIES = ["NUGEGODA", "RAJAGIRIYA", "MAHARAGAMA", "PANADURA", "DEHIWALA", "WELLAWATTE", "BATTARAMULLA", "KANDY",
          "KURUNEGALA", "KIRULAPONE", "COLOMBO 07", "CINNAMON GDNS", "HAVELOCK RD", "GALLE RD", "CITY CENTRE",
          "ALEXANDRA PL", "COLOMBO"]


ABBREVIATIONS = {"NUGE": "NUGEGODA", "RAJAG": "RAJAGIRIYA", "WELLA": "WELLAWATTE", "DEHI": "DEHIWALA",
                 "BATT": "BATTARAMULLA", "CINN": "CINNAMON GDNS", "MHRG": "MAHARAGAMA", "COL": "COLOMBO 07"}


def merchant_facts(raw: str) -> tuple:
    s = raw.upper()
    mcc, channel = next(((m, c) for k, m, c in MERCHANT_FACTS if k in s), ("5999", "POS"))
    city = next((c for c in CITIES if c in s), None)
    if city is None:
        city = next((full for abbr, full in ABBREVIATIONS.items() if abbr in s.split()), "COLOMBO")
    if "COLOMBO 07" in s or "COL-07" in s:
        city = "COLOMBO 07"
    return mcc, city[:13], channel


def luhn_complete(prefix15: str) -> str:
    total = 0
    for i, ch in enumerate(reversed(prefix15)):
        d = int(ch)
        if i % 2 == 0:
            d = d * 2 - 9 if d * 2 > 9 else d * 2
        total += d
    return prefix15 + str((10 - total % 10) % 10)


def card_number(cif: str, hint: str) -> str:
    """A full 16-digit test card number: the mock bank's BIN and last four, Luhn-valid."""
    bin6 = hint.replace(" ", "")[:4] + "00"
    last4 = hint.replace(" ", "")[-4:]
    mid = str(int(hashlib.sha256(cif.encode()).hexdigest(), 16))[:5]
    for d in range(10):                      # keep the last four digits: choose the 15th digit so Luhn fits
        n = bin6 + mid + str(d) + last4[:3]
        full = luhn_complete(n)
        if full.endswith(last4):
            return full
    return luhn_complete(bin6 + mid + "0" + last4[:3])


def account_number(cif: str) -> str:
    return "100" + str(int(hashlib.sha256(("acct" + cif).encode()).hexdigest(), 16))[:7]


# ---------------------------------------------------------------- writers

def money(v) -> str:
    return f"{float(v):.2f}"


def cents(v) -> int:
    return int(round(float(v) * 100))


def fdate(d: dt.date) -> str:
    """Finacle's date format."""
    return d.strftime("%d-%m-%Y")


def fstamp(t: dt.datetime) -> str:
    return t.strftime("%d-%m-%Y %H:%M:%S")


def write_finacle(table: str, business_date: dt.date, columns: list, rows: list, amount_col: str | None = None,
                  stamp: dt.date | None = None):
    """One Finacle table extract: H header, C column names, D rows, T trailer with the row count and hash total."""
    path = RAW / f"finacle/FIN_{table}_{(stamp or business_date):%Y%m%d}.dat"
    path.parent.mkdir(parents=True, exist_ok=True)
    run_id = hashlib.sha256(f"{table}{business_date}".encode()).hexdigest()[:10].upper()
    total = sum(float(r[columns.index(amount_col)]) for r in rows) if amount_col else 0.0
    lines = [f"H|{table}|{business_date:%d%m%Y}|FINACLE 10.2|EXT{run_id}", "C|" + "|".join(columns)]
    lines += ["D|" + "|".join("" if v is None else str(v) for v in r) for r in rows]
    lines.append(f"T|{len(rows)}|{total:.2f}")
    path.write_text("\n".join(lines) + "\n")


def write_json(path: Path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n")


def h(*parts) -> int:
    return int(hashlib.sha256("|".join(str(p) for p in parts).encode()).hexdigest(), 16)


def acid(kind: str, key: str) -> str:
    """Finacle's internal account id: letters and digits, never shown to the customer."""
    return kind + format(h("acid", kind, key) % 10 ** 7, "07d")


def add_months(d: dt.date, n: int) -> dt.date:
    y, m = divmod(d.month - 1 + n, 12)
    return dt.date(d.year + y, m + 1, d.day)          # every start day is <= 28


def ym_range(y, m, y2, m2):
    while (y, m) <= (y2, m2):
        yield y, m
        y, m = (y + 1, 1) if m == 12 else (y, m + 1)


# ---------------------------------------------------------------- reference codes (Finacle RCT)

SEGMENT_CODES = {"MASS": "MAS", "MASS_AFFLUENT": "MAF", "AFFLUENT": "AFF", "PRIVATE": "PVT"}
INCOME_SLABS = {"LKR_100K_300K": "02", "LKR_300K_500K": "03", "LKR_500K_1M": "04", "LKR_1M_PLUS": "05"}
#                 scheme   type   description                        product type  product code
SCHEMES = [("SB101", "SBA", "Savings Account - Regular", "SAVINGS", "SB-REGULAR"),
           ("TD012", "TDA", "Fixed Deposit - Regular", "FIXED_DEPOSIT", "TD-REGULAR"),
           ("HL001", "LAA", "Housing Loan - Floating Rate", "HOME", "HL-FLOAT"),
           ("PL002", "LAA", "Personal Loan - Fixed Rate", "PERSONAL", "PL-FIXED"),
           ("VL003", "LAA", "Vehicle Loan - Fixed Rate", "VEHICLE", "VL-FIXED"),
           ("EL004", "LAA", "Education Loan - Fixed Rate", "EDUCATION", "EL-FIXED")]
SCHEME_OF_TYPE = {s[3]: s[0] for s in SCHEMES}
TRAN_RMKS = {"SALARY": "SAL", "CEFT": "CEFT", "STANDING_ORDER": "SI", "CASH_WITHDRAWAL": "CWD", "LANKAQR": "LQR"}
SI_PURPOSES = {"FINANCE_COMPANY_LEASE": "LEASE", "INSURANCE_PREMIUM": "INSPRM", "UTILITY": "UTIL"}
COLL_TYPES = {"MORTG": "Mortgage over property", "VEHCL": "Vehicle (absolute ownership)", "GUAR": "Personal guarantee",
              "SALASG": "Salary assignment"}


def city_codes() -> dict:
    """A three-letter code per city the customers live in, as the bank's code table has them."""
    codes, used = {}, set()
    for city in sorted({c["city"].upper() for c in customers.values()}):
        letters = re.sub(r"[^A-Z]", "", city)
        code = (letters[0] + "".join(ch for ch in letters[1:] if ch not in "AEIOU"))[:3].ljust(3, "X")
        while code in used:
            code = code[:2] + chr(ord(code[2]) + 1)
        codes[city] = code
        used.add(code)
    return codes


CITY_CODES = city_codes()


def rct():
    rows = [["CITY", code, city.title(), "", ""] for city, code in sorted(CITY_CODES.items())]
    rows += [["SEGMENT", code, seg, "", ""] for seg, code in SEGMENT_CODES.items()]
    rows += [["INCOME_SLAB", code, band, "", ""] for band, code in INCOME_SLABS.items()]
    rows += [["SCHEME", s[0], s[2], s[3], s[4]] for s in SCHEMES]
    rows += [["TRAN_RMKS", code, channel, "", ""] for channel, code in TRAN_RMKS.items()]
    rows += [["SI_PURPOSE", code, group, "", ""] for group, code in SI_PURPOSES.items()]
    rows += [["COLL_TYPE", code, desc, "", ""] for code, desc in COLL_TYPES.items()]
    write_finacle("RCT", SNAPSHOT, ["REF_REC_TYPE", "REF_CODE", "REF_DESC", "REF_ATTR1", "REF_ATTR2"], rows)


# ---------------------------------------------------------------- Finacle: customers, accounts, transactions, deposits

def nic_facts(nic: str) -> tuple:
    """Sri Lankan NIC: birth year, then the day of the year (plus 500 for a woman)."""
    if len(nic) == 12:
        year, day = int(nic[:4]), int(nic[4:7])
    else:
        year, day = 1900 + int(nic[:2]), int(nic[2:5])
    female = day > 500
    day = day - 500 if female else day
    born = dt.date(year, 1, 1) + dt.timedelta(days=max(day, 1) - 1)
    return born, "F" if female else "M"


def opened_on(c: dict, cif: str) -> dt.date:
    return dt.date(SNAPSHOT.year - c["tenure"], 6 if c["tenure"] % 2 else 2, 1 + int(cif[-2:]) % 27)


BALANCES = {"C-1042": 845000, "C-2077": 1920000, "C-3301": 64000, "C-4410": 118000, "C-5120": 390000,
            "C-5233": 510000, "C-5347": 275000, "C-5458": 6400000, "C-5561": 152000, "C-5672": 1240000}
BALANCES |= {cif: p["balance"] for cif, p in POPULATION.items()}
FDS = [  # FD number, cif, principal, rate, term (months), start, maturity, instruction
    ("FD-778812", "C-1042", 3000000, 9.50, 12, dt.date(2025, 11, 23), dt.date(2026, 11, 23), "RENEW"),
    ("FD-779340", "C-5458", 10000000, 9.25, 24, dt.date(2025, 2, 1), dt.date(2027, 2, 1), "CREDIT_TO_ACCOUNT"),
    ("FD-780115", "C-2077", 1500000, 8.75, 6, dt.date(2026, 7, 15), dt.date(2027, 1, 15), "RENEW")]
SOS = [  # SO number, cif, payee group, payee name, amount, next date
    ("SO-33019", "C-4410", "FINANCE_COMPANY_LEASE", "LANKA BRIGHT FINANCE PLC", 88000, dt.date(2026, 12, 5)),
    ("SO-33102", "C-2077", "INSURANCE_PREMIUM", "CEYLON LIFE ASSURANCE", 18500, dt.date(2026, 12, 1)),
    ("SO-33187", "C-5458", "UTILITY", "CEYLON ELECTRICITY BOARD", 24000, dt.date(2026, 12, 10))]
#        cif       type         principal   rate   term  start                collateral code, description
LOANS = [("C-5672", "HOME",      18_000_000, 11.50, 240, dt.date(2019, 6, 5),  "MORTG", "Primary mortgage over the residential property"),
         ("C-3301", "PERSONAL",   1_200_000, 14.50,  36, dt.date(2025, 3, 28), "SALASG", "None (salary assignment)"),
         ("C-5120", "VEHICLE",    4_500_000, 13.00,  60, dt.date(2022, 1, 15), "VEHCL", "Vehicle, bank registered as absolute owner"),
         ("C-5233", "PERSONAL",   2_000_000, 15.00,  48, dt.date(2024, 2, 20), "SALASG", "None (salary assignment)"),
         ("C-2077", "EDUCATION",  3_000_000, 12.00,  60, dt.date(2023, 8, 10), "GUAR", "Personal guarantee of a family member")]
MISSED = {("C-3301", dt.date(2026, 9, 28)), ("C-3301", dt.date(2026, 10, 28))}
LATE = {("C-5233", dt.date(2025, 3, 20)): 13}


def loan_number(cif: str, kind: str) -> str:
    return "71" + str(h("loan", kind, cif))[:8]


def instalment(principal: float, rate_pct: float, months: int) -> float:
    r = rate_pct / 1200
    return round(principal * r / (1 - (1 + r) ** -months), 2)


def remaining_principal(principal: float, rate_pct: float, months: int, paid: int) -> float:
    r, emi = rate_pct / 1200, instalment(principal, rate_pct, months)
    bal = principal
    for _ in range(paid):
        bal = bal * (1 + r) - emi
    return round(max(bal, 0.0), 2)


def finacle():
    rct()
    sol = "042"
    # CMG: every customer (a full extract on the business date)
    cmg = []
    for cif, c in sorted(customers.items()):
        seg, inc, _, _ = EXTRA[cif]
        born, sex = nic_facts(c["nic"])
        cmg.append([cif, "INDIV", "MS" if sex == "F" else "MR", c["name"].upper(), fdate(born), sex, c["nic"], c["phone"],
                    CITY_CODES[c["city"].upper()], fdate(opened_on(c, cif)), SEGMENT_CODES[seg], INCOME_SLABS[inc], "ACT",
                    "N", fstamp(dt.datetime.combine(SNAPSHOT, dt.time(23, 10)))])
    write_finacle("CMG", SNAPSHOT, ["CIF_ID", "CUST_TYPE", "CUST_TITLE_CODE", "CUST_NAME", "CUST_DOB", "CUST_SEX",
                                    "NAT_ID_CARD_NUM", "CUST_COMMU_PHONE_NUM_1", "CUST_COMMU_CITY_CODE", "CUST_OPN_DATE",
                                    "SEGMENTATION_CLASS", "CUST_INCOME_SLAB", "CUST_STAT_CODE", "DEL_FLG", "LCHG_TIME"], cmg)

    # GAM: savings, deposits, loans; LAM, LRS, LDT, ITC, TAM, SIMT, COLMST alongside
    sb = {cif: acid("SB", cif) for cif in customers}
    gam, tam, itc, simt, lam, lrs, ldt, colmst = [], [], [], [], [], [], [], []
    last_tran = {}
    for cif, c in sorted(customers.items()):
        gam.append([sb[cif], account_number(cif), cif, sol, "SBA", "SB101", c["name"].upper(), "LKR", fdate(opened_on(c, cif)),
                    "N", money(BALANCES[cif]), "", "N", None])
    for number, cif, principal, rate, term, start, maturity, instruction in FDS:
        a = acid("TD", number)
        gam.append([a, "0" + sol + number.split("-")[1], cif, sol, "TDA", "TD012", customers[cif]["name"].upper(), "LKR",
                    fdate(start), "N", money(principal), "", "N", fdate(start)])
        tam.append([a, money(principal), term, fdate(start), fdate(maturity), money(principal * (1 + rate * term / 1200)),
                    "Y" if instruction == "RENEW" else "N", "Y" if instruction != "RENEW" else "N",
                    "" if instruction == "RENEW" else sb[cif], "N"])
        itc.append([a, f"TDF{term:02d}", f"{rate - 0.25:.2f}", "0.25", fdate(start)])
    for number, cif, group, payee, amount, next_date in SOS:
        simt.append([number.split("-")[1], cif, sb[cif], payee, SI_PURPOSES[group], money(amount), "M", fdate(next_date), "N"])
    window = add_months(SNAPSHOT, -24)
    for cif, kind, principal, rate, term, start, coll_code, coll_desc in LOANS:
        number = loan_number(cif, kind)
        a = acid("LA", number)
        emi = instalment(principal, rate, term)
        due_dates = [add_months(start, i) for i in range(1, term + 1) if add_months(start, i) <= SNAPSHOT]
        paid_count = sum(1 for d in due_dates if (cif, d) not in MISSED)
        balance = remaining_principal(principal, rate, term, paid_count)
        gam.append([a, number, cif, sol, "LAA", SCHEME_OF_TYPE[kind], customers[cif]["name"].upper(), "LKR", fdate(start), "N",
                    money(-balance), "", "N", fdate(due_dates[-1]) if due_dates else None])
        lam.append([a, money(principal), fdate(start), term, fdate(add_months(start, 1)), fdate(add_months(start, term)), "N"])
        lrs.append([a, "EIDEM", fdate(add_months(start, 1)), "M", term, money(emi)])
        itc.append([a, SCHEME_OF_TYPE[kind] + ("F" if kind == "HOME" else "X"), f"{rate - 0.50:.2f}", "0.50", fdate(start)])
        colmst.append(["CL" + number[-6:], a, coll_code, coll_desc])
        for i, due in enumerate(due_dates, start=1):
            if due <= window:
                continue
            if (cif, due) in MISSED:
                ldt.append([a, i, fdate(due), fdate(due), "EIDEM", money(emi), money(0), None, "N"])
            else:
                paid = due + dt.timedelta(days=LATE.get((cif, due), -(i % 3)))
                ldt.append([a, i, fdate(due), fdate(due), "EIDEM", money(emi), money(emi), fdate(paid), "N"])

    # HTD: 24 months of account transactions, one file per transaction date
    salary = {"C-1042": ("NEXORA TECHNOLOGIES PVT LTD", 380000, 25), "C-4410": ("BLUEWAVE APPARELS LTD", 245000, 28),
              "C-2077": ("CEYLON ASSURANCE PLC", 520000, 25), "C-5120": ("HARBOUR LOGISTICS PVT LTD", 310000, 27),
              "C-5233": ("LAKESIDE HOSPITALS PLC", 295000, 25), "C-5347": ("NORTHWIND SOFTWARE PVT LTD", 340000, 26),
              "C-5458": ("GOLDEN PALM HOLDINGS PLC", 1150000, 25), "C-5561": ("HILL COUNTRY TEA PLC", 230000, 28),
              "C-5672": ("BAYSIDE CONSULTING PVT LTD", 610000, 25), "C-3301": ("CITY MOTORS PVT LTD", 120000, 28)}
    txns = []
    for cif, (employer, amount, day) in salary.items():
        for y, m in ym_range(2024, 11, 2026, 10):
            txns.append((cif, dt.datetime(y, m, day, 8, 0), amount, "C", "SALARY",
                         f"SAL CREDIT {employer[:24].strip()} {dt.date(y, m, 1):%b}".upper()))
    for y, m in ym_range(2024, 11, 2026, 10):   # Kavin's finance-company housing loan, Mohan's lease
        txns.append(("C-1042", dt.datetime(y, m, 1, 6, 30), 88000, "D", "CEFT", "CEFT LANKA BRIGHT FIN PLC REF LN/KUR/0442"))
        txns.append(("C-4410", dt.datetime(y, m, 5, 6, 30), 88000, "D", "STANDING_ORDER", "SO 0091-LBRIGHT COLL A/C 9920 LEASE VH/CAB-221"))
    txns.append(("C-1042", dt.datetime(2025, 8, 2, 11, 15), 88000, "D", "CASH_WITHDRAWAL", "CASH WDL KURUNEGALA BR 0442 - kavin ln pymt"))
    for d, a, what in [((2026, 8, 9), 95000, "column work"), ((2026, 9, 14), 150000, "slab concrete 2nd payment"),
                       ((2026, 10, 18), 120000, "roof timber advance")]:
        txns.append(("C-1042", dt.datetime(*d, 16, 20), a, "D", "LANKAQR", f"LANKAQR R.M. BANDARA - {what}"))
    by_day = {}
    for cif, when, amount, part, channel, narrative in txns:
        tran_id = "S" + format(h(cif, when, channel) % 10 ** 7, "07d")
        tran_type = "C" if channel == "CASH_WITHDRAWAL" else "T"
        sub_type = "BI" if channel in ("SALARY", "STANDING_ORDER") else "CI"
        by_day.setdefault(when.date(), []).append([fdate(when.date()), tran_id, 1, sb[cif], part, money(amount), "LKR",
                                                   tran_type, sub_type, narrative, TRAN_RMKS[channel], fdate(when.date()),
                                                   fstamp(when), "Y", "N"])
        last_tran[cif] = max(last_tran.get(cif, when.date()), when.date())
    for day, rows in sorted(by_day.items()):
        write_finacle("HTD", day, ["TRAN_DATE", "TRAN_ID", "PART_TRAN_SRL_NUM", "ACID", "PART_TRAN_TYPE", "TRAN_AMT",
                                   "TRAN_CRNCY_CODE", "TRAN_TYPE", "TRAN_SUB_TYPE", "TRAN_PARTICULAR", "TRAN_RMKS",
                                   "VALUE_DATE", "PSTD_DATE", "PSTD_FLG", "DEL_FLG"],
                      sorted(rows, key=lambda r: r[12]), "TRAN_AMT")
    for row in gam:                              # savings accounts: the last day they moved
        if row[4] == "SBA":
            row[13] = fdate(last_tran[row[2]]) if row[2] in last_tran else None

    write_finacle("GAM", SNAPSHOT, ["ACID", "FORACID", "CIF_ID", "SOL_ID", "SCHM_TYPE", "SCHM_CODE", "ACCT_NAME",
                                    "ACCT_CRNCY_CODE", "ACCT_OPN_DATE", "ACCT_CLS_FLG", "CLR_BAL_AMT", "FREZ_CODE", "DEL_FLG",
                                    "LAST_TRAN_DATE"], gam, "CLR_BAL_AMT")
    write_finacle("TAM", SNAPSHOT, ["ACID", "DEPOSIT_AMOUNT", "DEPOSIT_PERIOD_MTHS", "OPEN_EFFECTIVE_DATE", "MATURITY_DATE",
                                    "MATURITY_AMOUNT", "AUTO_RENEWAL_FLG", "AUTO_CLOSURE_FLG", "REPAYMENT_ACID", "DEL_FLG"],
                  tam, "DEPOSIT_AMOUNT")
    write_finacle("ITC", SNAPSHOT, ["ENTITY_ID", "INT_TBL_CODE", "BASE_PCNT", "PREF_PCNT", "START_DATE"], itc)
    write_finacle("SIMT", SNAPSHOT, ["SI_SRL_NUM", "CIF_ID", "DR_ACID", "CR_ACCT_NAME", "PURPOSE_CODE", "AMOUNT", "SI_FREQ_TYPE",
                                     "NEXT_EXEC_DATE", "DEL_FLG"], simt, "AMOUNT")
    write_finacle("LAM", SNAPSHOT, ["ACID", "DIS_AMT", "DIS_SHDL_DATE", "REP_PERD_MTHS", "EI_PERD_START_DATE",
                                    "EI_PERD_END_DATE", "DEL_FLG"], lam, "DIS_AMT")
    write_finacle("LRS", SNAPSHOT, ["ACID", "FLOW_ID", "FLOW_START_DATE", "LR_FREQ_TYPE", "NUM_OF_FLOWS", "FLOW_AMT"], lrs,
                  "FLOW_AMT")
    write_finacle("LDT", SNAPSHOT, ["ACID", "SHDL_NUM", "DMD_DATE", "DMD_EFF_DATE", "DMD_FLOW_ID", "DMD_AMT", "TOT_ADJ_AMT",
                                    "LAST_ADJ_DATE", "DEL_FLG"],
                  sorted(ldt, key=lambda r: (dt.datetime.strptime(r[2], "%d-%m-%Y"), r[0])), "DMD_AMT")
    write_finacle("COLMST", SNAPSHOT, ["COLL_ID", "ACID", "COLL_TYPE_CODE", "COLL_DESC"], colmst)


# ---------------------------------------------------------------- the card management system

CMS_PRODUCT = {("NOVA", "CLASSIC"): "VCL1", ("NOVA", "GOLD"): "VGD1", ("NOVA", "PLATINUM"): "VPT1", ("NOVA", "INFINITE"): "VIN1",
               ("ORBIT", "GOLD"): "MGD1", ("ORBIT", "PLATINUM"): "MPT1"}
ENTRY_MODE = {"CONTACTLESS": "07", "POS": "05", "ECOM": "81"}


def cms():
    pans = {cif: card_number(cif, c["pan_hint"]) for cif, c in cards.items()}
    rows = []
    for cif, c in sorted(cards.items()):
        _, _, opened, util = EXTRA[cif]
        issued = dt.date.fromisoformat(opened)
        expiry = add_months(dt.date(issued.year, issued.month, 1), 48)
        while expiry <= SNAPSHOT:                # reissued on expiry: a renewed card keeps its number
            expiry = add_months(expiry, 36)
        limit = cents(c["credit_limit"])
        rows.append([pans[cif], cif, CMS_PRODUCT[(c["network"], c["tier"])], "00", f"{expiry:%y%m}", f"{issued:%Y%m%d}",
                     limit, int(round(limit * util / 100)), "P"])
    path = RAW / f"cms/CMS_CARDMAST_{STAMP}.txt"
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = [f"HDR|CMS|CARDMAST|{STAMP}",
             "PAN|CIF_NO|CARD_PRODUCT|CARD_STATUS|EXPIRY_YYMM|ISSUE_DATE|CREDIT_LIMIT|OUTSTANDING_BAL|PRIMARY_SUPP"]
    lines += ["|".join(str(v) for v in r) for r in rows]
    lines.append(f"TRL|{len(rows)}|{sum(r[6] for r in rows)}")
    path.write_text("\n".join(lines) + "\n")

    # Posted transactions: one fixed-width file per posting day; a purchase posts the day after it happens.
    by_day = {}
    for t in card_txns:
        x = h(t["txn"])
        when = t.get("time") or (dt.datetime.fromisoformat(t["date"])
                                 + dt.timedelta(hours=9 + x % 10, minutes=x // 10 % 60, seconds=x // 600 % 60))
        posted = (when + dt.timedelta(days=1)).date()
        mcc, city, channel = merchant_facts(t["merchant"])
        amount = f"{cents(t['amount']):012d}"
        rec = ("01" + pans[t["cif"]] + f"{when:%Y%m%d%H%M%S}" + f"{posted:%Y%m%d}" + "05" + amount + "144" + amount + "144"
               + mcc + t["merchant"].upper()[:25].ljust(25) + city[:13].ljust(13) + "LK"
               + format(x % 10 ** 8, "08d") + format(x // 7 % 10 ** 6, "06d") + ENTRY_MODE[channel]
               + ("T" + hashlib.sha256(t["txn"].encode()).hexdigest()[:7].upper()).ljust(12))
        assert len(rec) == 144, len(rec)
        by_day.setdefault(posted, []).append((when, rec, cents(t["amount"])))
    day = min(by_day)
    while day <= SNAPSHOT:                       # every posting day has a file, even with nothing posted
        recs = sorted(by_day.get(day, []))
        body = [f"HDR{day:%Y%m%d}"] + [r[1] for r in recs] + [f"TRL{len(recs):08d}{sum(r[2] for r in recs):015d}"]
        (RAW / f"cms/CMS_POSTED_{day:%Y%m%d}.txt").write_text("\n".join(body) + "\n")
        day += dt.timedelta(days=1)

    write_json(RAW / "api/cms/v1/products.json", {"products": [
        {"productCode": p[0], "cmsProductCode": CMS_PRODUCT[(p[2], p[3])], "name": p[1], "network": p[2], "tier": p[3],
         "cardType": p[4], "annualFee": {"amount": float(p[5]), "currency": "LKR"},
         "minMonthlyIncome": {"amount": float(p[6]), "currency": "LKR"}, "activeFrom": p[7], "activeTo": None}
        for p in PRODUCTS]})


# ---------------------------------------------------------------- APIs: promotions, consents, loan applications; aliases

def apis():
    def tiers(network, tier_list, card_type, discount, min_bill, cap):
        return [{"network": network, "tier": t, "card_type": card_type, "discount_pct": discount,
                 "min_bill_lkr": min_bill, "max_discount_per_bill_lkr": cap} for t in tier_list]

    texts = {k: v for k, v in [(m.group(1), m.group(2)) for m in
                               re.finditer(r'promoId: "([^"]+)",[^}]*?text: "([^"]+)"', bal("data_story.bal"), re.S)]}
    promos = [
        {"promo_id": "NOV26-FRESHLANE-SAT", "merchant_brand": "FreshLane", "merchant_ids": ["M-FRESHLANE"], "mcc": "5411",
         "days_of_week": ["SAT"], "valid_from": "2026-11-01", "valid_to": "2026-11-30", "channel": "IN_STORE",
         "funded_by": "PARTNER", "terms_text": texts.get("NOV26-FRESHLANE-SAT"),
         "tiers": tiers("NOVA", ["PLATINUM", "INFINITE"], "CREDIT", 20, 10000.00, 3000.00)},
        {"promo_id": "NOV26-PALMGROVE-WKDY", "merchant_brand": "Palmgrove Hotels & Resorts", "merchant_ids": ["M-PALMGROVE-GRAND"],
         "mcc": "7011", "days_of_week": ["MON", "TUE", "WED", "THU"], "valid_from": "2026-11-01", "valid_to": "2026-11-30",
         "channel": "IN_STORE", "funded_by": "PARTNER", "terms_text": texts.get("NOV26-PALMGROVE-WKDY"),
         "tiers": tiers("NOVA", ["CLASSIC", "GOLD", "PLATINUM", "INFINITE"], "CREDIT", 15, None, None)
                  + tiers("ORBIT", ["GOLD", "PLATINUM"], "CREDIT", 15, None, None)},
        {"promo_id": "NOV26-TUKGO-FOOD", "merchant_brand": "TukGo Food", "merchant_ids": ["M-TUKGO-FOOD"], "mcc": "5812",
         "days_of_week": ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"], "valid_from": "2026-11-01", "valid_to": "2026-11-30",
         "channel": "ONLINE", "funded_by": "PARTNER", "terms_text": texts.get("NOV26-TUKGO-FOOD"),
         "tiers": tiers("NOVA", ["CLASSIC", "GOLD", "PLATINUM", "INFINITE"], "CREDIT", None, 3000.00, 500.00)},
        {"promo_id": "NOV26-HOMEMART-WED", "merchant_brand": "Homemart", "merchant_ids": ["M-HOMEMART"], "mcc": "5411",
         "days_of_week": ["WED"], "valid_from": "2026-11-01", "valid_to": "2026-11-30", "channel": "IN_STORE",
         "funded_by": "BANK", "terms_text": texts.get("NOV26-HOMEMART-WED"),
         "tiers": tiers("ORBIT", ["GOLD", "PLATINUM"], "CREDIT", 10, 7500.00, 1500.00)},
    ]
    for p in promos:
        assert p["terms_text"], p["promo_id"]
    write_json(RAW / "api/marketing/v1/promotions.json", {"promotions": promos})

    for i, cif in enumerate(sorted(customers)):
        write_json(RAW / f"api/crm/v1/consents/{cif}.json", {
            "cif": cif, "marketing_sms": True, "marketing_push": cif != "C-4410", "marketing_email": i % 3 == 0,
            "do_not_disturb": False, "preferred_channel": "SMS" if cif == "C-4410" else "PUSH",
            "updated_at": f"2026-{10 - i % 3:02d}-0{2 + i % 7}T09:15:00+05:30"})

    lkr = lambda v: {"amount": float(v), "currency": "LKR"}
    write_json(RAW / "api/los/v1/applications.json", {"applications": [
        {"applicationNumber": "APP2026100217", "cifId": "C-1042", "productType": "HOME", "requestedAmount": lkr(9_500_000),
         "purpose": "House construction in Kurunegala", "applicationDate": "2026-10-02", "stage": "CREDIT_REVIEW",
         "channelCode": "BRN", "decision": None},
        {"applicationNumber": "APP2026081163", "cifId": "C-4410", "productType": "VEHICLE", "requestedAmount": lkr(6_000_000),
         "purpose": "Purchase of a family car", "applicationDate": "2026-08-11", "stage": "REJECTED", "channelCode": "BRN",
         "decision": {"date": "2026-08-20", "reason": "Existing lease commitments"}},
        {"applicationNumber": "APP2026111205", "cifId": "C-5347", "productType": "PERSONAL", "requestedAmount": lkr(1_500_000),
         "purpose": "Wedding expenses", "applicationDate": "2026-11-12", "stage": "SUBMITTED", "channelCode": "MAPP",
         "decision": None}]})

    aliases = [  # pattern (SQL LIKE), merchant_id, brand, category
        ("FRESHLANE EXPRESS%", "M-FRESHLANE-EXPRESS", "FreshLane Express", "CONVENIENCE"),
        ("FRESHLANE MARKET%", "M-FRESHLANE", "FreshLane", "SUPERMARKET"),
        ("FRESH LANE MKT%", "M-FRESHLANE", "FreshLane", "SUPERMARKET"),
        ("FLM*FRESHLANE%", "M-FRESHLANE", "FreshLane", "SUPERMARKET"),
        ("POS % FRESHLANE MKT%", "M-FRESHLANE", "FreshLane", "SUPERMARKET"),
        ("HOMEMART%", "M-HOMEMART", "Homemart", "SUPERMARKET"),
        ("HOMEMART STORES%", "M-HOMEMART", "Homemart", "SUPERMARKET"),
        ("GREENBASKET%", "M-GREENBASKET", "GreenBasket", "SUPERMARKET"),
        ("TUKGO FOOD%", "M-TUKGO-FOOD", "TukGo Food", "FOOD_DELIVERY"),
        ("SWIFTRIDE *TRIP%", "M-SWIFTRIDE", "SwiftRide", "RIDE_HAILING"),
        ("PALMGROVE GRAND%", "M-PALMGROVE-GRAND", "Palmgrove Grand Colombo", "HOTEL_DINING"),
        ("THREADLINE%", "M-THREADLINE", "Threadline", "FASHION"),
        ("SIGNAL TELECOM%", "M-SIGNAL", "Signal Telecom", "TELECOM"),
        ("MERIDIAN%", "M-MERIDIAN", "Meridian Fuel", "FUEL"),
        ("ISLAND TILES%", "M-LANKA-TILES", "Island Tiles", "HOME_IMPROVEMENT"),
        ("SUMANADASA HARDWARE%", "M-SUMANADASA-HW", "Sumanadasa Hardware", "HARDWARE"),
        ("KURU BUILDING MATERIALS%", "M-KURU-BUILDING", "Kuru Building Materials", "HARDWARE"),
    ]
    path = RAW / "reference/merchant_aliases.csv"
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(["pattern", "merchant_id", "brand", "category", "approved_by", "version"])
        for a in aliases:
            w.writerow([*a, "cards-marketing", 3])


def main():
    import shutil
    for old in ("sftp", "finacle", "cms", "api", "reference"):   # the v1 landing zone and any earlier v2 run
        shutil.rmtree(RAW / old, ignore_errors=True)
    finacle()
    cms()
    apis()
    files = sorted(p.relative_to(RAW) for p in RAW.rglob("*") if p.is_file())
    print(f"Wrote {len(files)} raw files under {RAW.relative_to(REPO)}/ for business date {SNAPSHOT}")


if __name__ == "__main__":
    main()
