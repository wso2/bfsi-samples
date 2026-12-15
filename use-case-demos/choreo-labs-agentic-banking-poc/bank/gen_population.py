"""Writes the mock bank's background population: 90 customers besides the 10 story customers in data_story.bal.

    python3 bank/gen_population.py

Deterministic (seeded): the same 90 customers, cards and card transactions every run. Outputs
  bank/data_population.bal      customers, cards, raw card transactions and pseudonyms, in the formats
                                     data_story.bal uses (the raw-source generator parses both files)
  bank/population_extra.json    what only the source systems hold: segment, income band, card opened,
                                     utilisation, savings balance

Each customer has one shopping habit (an archetype) plus everyday spend (phone bill, fuel, rides, dining), on
messy statement strings, from 15 August to 21 November 2026. The habits give a promotion something to find:
Saturday FreshLane regulars on every tier and both networks, Saturday shoppers whose bills are under a minimum,
FreshLane shoppers on other days, FreshLane Express (a different merchant), Homemart and GreenBasket shoppers, and
weekday TukGo Food orders.
"""
import datetime as dt
import json
import random
from pathlib import Path

HERE = Path(__file__).resolve().parent
rng = random.Random(20261122)
START, END = dt.date(2026, 8, 15), dt.date(2026, 11, 21)

NAMES = {  # community: (first names, last names, weight)
    "sinhala": (["Amaya", "Nimal", "Sachini", "Dinesh", "Hiruni", "Kasun", "Ishara", "Lahiru", "Tharushi", "Chamara",
                 "Nethmi", "Pradeep", "Yasodha", "Sanjeewa", "Dulani", "Ruwini", "Gayan", "Madhavi", "Asanka", "Piumi",
                 "Thilina", "Rashmi", "Ashan", "Shehan", "Nadeeka", "Chathura", "Upeksha", "Harsha", "Sewwandi",
                 "Roshan", "Pathum", "Tharaka", "Dilshan", "Kumari", "Sanduni", "Mahesh", "Prasanna", "Gimhani"],
                ["Perera", "Fernando", "Silva", "de Silva", "Jayawardena", "Wickramasinghe", "Bandara", "Herath",
                 "Dissanayake", "Rathnayake", "Gunasekara", "Karunaratne", "Wijesinghe", "Senanayake", "Abeysekera",
                 "Kumarasinghe", "Ranasinghe", "Weerasinghe", "Mendis", "Peiris", "Cooray", "Rodrigo"], 70),
    "tamil": (["Suresh", "Kavitha", "Vithya", "Ramesh", "Janani", "Anjali", "Prakash", "Tharani", "Senthil", "Nirosha"],
              ["Sivarajah", "Thurairajah", "Ratnam", "Kanagaratnam", "Balasubramaniam", "Shanmugam", "Yogarajah"], 18),
    "muslim": (["Mohamed", "Ayesha", "Rizwan", "Fazna", "Imran", "Shamila", "Rifkhan", "Nuzla"],
               ["Hameed", "Marikar", "Nazeer", "Farook", "Cassim", "Ismail"], 12),
}
#        city (core)    statement area   FLM abbreviation
AREAS = [("Nugegoda", "NUGEGODA", "NUGE"), ("Rajagiriya", "RAJAGIRIYA", "RAJAG"), ("Maharagama", "MAHARAGAMA", None),
         ("Panadura", "PANADURA", None), ("Dehiwala", "DEHIWALA", "DEHI"), ("Wellawatte", "WELLAWATTE", "WELLA"),
         ("Battaramulla", "BATTARAMULLA", None), ("Kandy", "KANDY", None), ("Kurunegala", "KURUNEGALA", None),
         ("Colombo", "COLOMBO 07", None), ("Colombo", "COLOMBO", None)]

#          archetype            count
PLAN = [("FRESHLANE_SAT",          14),   # every Saturday at FreshLane, bills 10.5k-19k
        ("FRESHLANE_SAT_SMALL",     6),   # Saturdays at FreshLane, bills under 10k
        ("FRESHLANE_SAT_SOMETIMES", 6),   # a Saturday at FreshLane once or twice a month
        ("FRESHLANE_SUN",           6),   # FreshLane on Sundays
        ("FRESHLANE_WEEKDAY",       6),   # FreshLane on weekday evenings
        ("FRESHLANE_EXPRESS",       6),   # FreshLane Express (a different merchant), often
        ("HOMEMART",               8),
        ("GREENBASKET",             8),
        ("TUKGO_WEEKDAY",      12),   # weekday TukGo Food orders
        ("EVERYDAY",            18)]   # no strong habit
#        network       tier        weight
TIERS = [("NOVA", "CLASSIC", 30), ("NOVA", "GOLD", 32), ("NOVA", "PLATINUM", 14), ("NOVA", "INFINITE", 6),
         ("ORBIT", "GOLD", 12), ("ORBIT", "PLATINUM", 6)]
LIMITS = {"CLASSIC": (100_000, 350_000), "GOLD": (400_000, 900_000), "PLATINUM": (1_000_000, 1_800_000),
          "INFINITE": (2_000_000, 3_500_000)}
SEGMENT = {"CLASSIC": ("MASS", "LKR_100K_300K"), "GOLD": ("MASS_AFFLUENT", "LKR_300K_500K"),
           "PLATINUM": ("AFFLUENT", "LKR_500K_1M"), "INFINITE": ("PRIVATE", "LKR_1M_PLUS")}
BIN = {"NOVA": ["9901", "9902", "9903", "9904"], "ORBIT": ["9951", "9952"]}   # fictional range: no real card scheme
REF_CHARS = "0123456789ABCDEFGHJKLMNPQRSTUVWXYZ"
STORY_REFS = {"R-7Q2K", "R-3M8D", "R-9X4B", "R-2H6T", "R-5W1N", "R-8C7J", "R-4L9P", "R-6F3V", "R-1Z5R", "R-0K8S"}


def days(weekdays):
    d = START
    while d <= END:
        if d.weekday() in weekdays:
            yield d
        d += dt.timedelta(days=1)


def freshlane(area, abbr):
    forms = [f"FRESHLANE MARKET {area}", f"POS {rng.randint(1000, 9999)} FRESHLANE MKT {area}", f"FRESHLANE MARKET - {area}",
             f"FRESH LANE MKT {area}"]
    if abbr:
        forms.append(f"FLM*FRESHLANE {abbr}")
    return rng.choice(forms)


def amount(lo, hi):
    return int(round(rng.uniform(lo, hi) / 10) * 10)


def habit(kind, area, abbr):
    """The archetype's purchases: (date, merchant string, amount)."""
    out = []
    if kind == "FRESHLANE_SAT":
        lo = rng.choice([10_500, 11_500, 13_000, 15_000])
        for d in days({5}):
            if rng.random() < 0.85:
                out.append((d, freshlane(area, abbr), amount(lo, lo + 4_500)))
    elif kind == "FRESHLANE_SAT_SMALL":
        for d in days({5}):
            if rng.random() < 0.8:
                out.append((d, freshlane(area, abbr), amount(4_200, 9_400)))
    elif kind == "FRESHLANE_SAT_SOMETIMES":
        for d in days({5}):
            if rng.random() < 0.35:
                out.append((d, freshlane(area, abbr), amount(9_000, 16_000)))
    elif kind == "FRESHLANE_SUN":
        for d in days({6}):
            if rng.random() < 0.8:
                out.append((d, freshlane(area, abbr), amount(9_000, 17_000)))
    elif kind == "FRESHLANE_WEEKDAY":
        for d in days({rng.choice([1, 2, 3])}):
            if rng.random() < 0.75:
                out.append((d, freshlane(area, abbr), amount(6_000, 14_000)))
    elif kind == "FRESHLANE_EXPRESS":
        for d in days({0, 1, 2, 3, 4, 5, 6}):
            if rng.random() < 0.22:
                out.append((d, f"FRESHLANE EXPRESS {area}", amount(900, 4_800)))
    elif kind == "HOMEMART":
        day = rng.choice([2, 5, 6])
        for d in days({day}):
            if rng.random() < 0.8:
                out.append((d, rng.choice([f"HOMEMART {area}", f"HOMEMART STORES {area}"]),
                            amount(7_000, 16_000)))
    elif kind == "GREENBASKET":
        for d in days({0, 1, 2, 3, 4, 5, 6}):
            if rng.random() < 0.16:
                out.append((d, f"GREENBASKET {area}", amount(3_500, 12_000)))
    elif kind == "TUKGO_WEEKDAY":
        picks = rng.sample([0, 1, 2, 3, 4], rng.choice([2, 3]))
        lo = rng.choice([2_200, 3_000, 4_000])
        for d in days(set(picks)):
            if rng.random() < 0.8:
                out.append((d, f"TUKGO FOOD {area}", amount(lo, lo + 2_500)))
    return out


def everyday(area):
    """Spend everyone has: phone bill, fuel, rides, now and then a meal out or clothes, a supermarket run."""
    out = []
    bill_day = rng.randint(3, 25)
    for month in (8, 9, 10, 11):
        d = dt.date(2026, month, bill_day)
        if START <= d <= END:
            out.append((d, "SIGNAL TELECOM BILL PMT", amount(2_000, 7_500)))
    for d in days({0, 1, 2, 3, 4, 5, 6}):
        r = rng.random()
        if r < 0.05:
            out.append((d, f"MERIDIAN FUEL {rng.choice(['HAVELOCK RD', 'GALLE RD', area])}", amount(5_000, 12_000)))
        elif r < 0.08:
            out.append((d, "SWIFTRIDE *TRIP SWIFTRIDE.LK", amount(700, 2_600)))
        elif r < 0.09:
            out.append((d, f"THREADLINE {rng.choice(['ALEXANDRA PL', 'CITY CENTRE'])}", amount(4_500, 18_000)))
        elif r < 0.095:
            out.append((d, "PALMGROVE GRAND COLOMBO", amount(12_000, 38_000)))
        elif r < 0.11:
            out.append((d, rng.choice([f"GREENBASKET {area}", f"FRESHLANE EXPRESS {area}"]), amount(1_200, 6_500)))
    return out


# A second weekly habit for some customers, so every promotion the partnerships team has drafted finds its regulars
# (the agent's rule: 3+ visits at the merchant on the promotion's weekday in a month). Its own seed: the customers,
# cards and first habits above are unchanged.
second = random.Random(20261207)
#          habit             customers  weekdays (one is theirs)  visit chance  merchant                      bill (LKR)
SECOND = [("GREENBASKET_WKND",    14,    [5, 6],                  0.85, lambda a: f"GREENBASKET {a}",         (5_500, 14_000)),
          ("PALMGROVE_FRI",       14,    [4],                     0.8,  lambda a: "PALMGROVE GRAND COLOMBO",  (16_000, 40_000)),
          ("THREADLINE_FRI",      14,    [4],                     0.8,  lambda a: f"THREADLINE {second.choice(['ALEXANDRA PL', 'CITY CENTRE'])}", (8_500, 20_000)),
          ("MERIDIAN_MON",        14,    [0],                     0.85, lambda a: f"MERIDIAN FUEL {second.choice(['HAVELOCK RD', 'GALLE RD', a])}", (5_000, 12_000)),
          ("TUKGO_WEEKDAY",        8,    [0, 1, 2, 3, 4],         0.8,  lambda a: f"TUKGO FOOD {a}",          (3_200, 6_000)),
          ("HOMEMART_WED",        12,    [2],                     0.85, lambda a: f"HOMEMART {a}",            (4_000, 15_000)),
          ("SWIFTRIDE_WEEKDAY",   12,    [0, 1, 2, 3, 4],         0.85, lambda a: "SWIFTRIDE *TRIP SWIFTRIDE.LK", (900, 3_000))]


def second_habits(n):
    """{customer index: [(habit, weekday), ...]}: each habit goes to its own customers, at most two habits each."""
    out, load = {}, [0] * n
    for name, count, wdays, *_ in SECOND:
        pool = [i for i in range(n) if load[i] < 2]
        for i in second.sample(pool, count):
            out.setdefault(i, []).append((name, second.choice(wdays)))
            load[i] += 1
    return out


def second_rows(habits, area):
    rows = []
    for name, wd in habits:
        _, _, _, p, merchant, (lo, hi) = next(h for h in SECOND if h[0] == name)
        for d in days({wd}):
            if second.random() < p:
                rows.append((d, merchant(area), int(round(second.uniform(lo, hi) / 10) * 10)))
    return rows


def main():
    kinds = [k for k, n in PLAN for _ in range(n)]
    rng.shuffle(kinds)
    used_names, used_refs = set(), set(STORY_REFS)
    customers, cards, txns, refs, extra = [], [], [], [], {}
    seconds = second_habits(len(kinds))
    for i, kind in enumerate(kinds):
        cif = f"C-{6001 + i}"
        while True:
            pool = rng.choices(list(NAMES.values()), [w for *_, w in NAMES.values()])[0]
            first, last = rng.choice(pool[0]), rng.choice(pool[1])
            if (first, last) not in used_names:
                used_names.add((first, last))
                break
        city, area, abbr = rng.choice(AREAS)
        network, tier = rng.choices([(n, t) for n, t, _ in TIERS], [w for *_, w in TIERS])[0]
        if kind == "FRESHLANE_SAT" and i % 5 == 0:        # some Saturday regulars already hold a qualifying card
            network, tier = "NOVA", rng.choice(["PLATINUM", "INFINITE"])
        born = rng.randint(1962, 2002)
        tenure = rng.randint(1, min(20, 2026 - born - 18))
        nic = f"{born}{rng.randint(1, 366) + (500 if rng.random() < 0.5 else 0):03d}0000{rng.randint(10000, 99999) % 10}"   # serial 0000: fictional
        while True:
            ref = "R-" + "".join(rng.choice(REF_CHARS) for _ in range(4))
            if ref not in used_refs:
                used_refs.add(ref)
                break
        card_id = f"CC-{70 + i % 30}-{cif[2:]}"
        limit = int(round(rng.uniform(*LIMITS[tier]) / 50_000) * 50_000)
        missed = 1 if rng.random() < 0.08 else 0
        customers.append(f'    "{cif}": {{customerId: "{cif}", fullName: "{first} {last}", nic: "{nic}", '
                         f'mobile: "+9400{str(rng.randint(10000000, 89999999))[-7:]}", city: "{city}", tenureYears: {tenure}}}')
        cards.append(f'    "{cif}": {{cardId: "{card_id}", customerId: "{cif}", nameOnCard: "{first[0]} {last.upper()}", '
                     f'maskedPan: "{rng.choice(BIN[network])} **** **** {cif[2:]}", network: "{network}", tier: "{tier}", '
                     f'cardType: "CREDIT", creditLimit: {limit}, missedPayments12m: {missed}}}')
        rows = sorted(habit(kind, area, abbr) + everyday(area) + second_rows(seconds.get(i, []), area))
        lines = [f'        tx("T{cif[2:]}-{n:02d}", "{card_id}", "{d.isoformat()}", "{d.strftime("%A")}", "{m}", {a})'
                 for n, (d, m, a) in enumerate(rows, 1)]
        txns.append(f'    "{cif}": [\n' + ",\n".join(lines) + "\n    ]")
        refs.append(f'"{cif}": "{ref}"')
        segment, income = SEGMENT[tier]
        opened = dt.date(2026 - min(tenure, 8), rng.randint(1, 12), rng.randint(1, 28))
        extra[cif] = {"segment": segment, "income": income, "opened": opened.isoformat(),
                      "utilisation": round(rng.uniform(8, 70), 2), "balance": int(rng.uniform(25_000, 3_000_000) // 1000 * 1000),
                      "archetype": kind, "second_habits": [h for h, _ in seconds.get(i, [])]}

    import re
    demo = (HERE / "data_story.bal").read_text()
    block = demo[demo.index("storyRefs = {"):]
    story = re.findall(r'"(C-\d+)": "(R-\w+)"', block[:block.index("};")])
    # The curation's vault (data/pipeline/vault_seed.csv) decides each customer's pseudonym, so the refs
    # the agent reads from the curated data resolve here (GET /refs/{ref}). Generated refs are only a fallback.
    seed = HERE.parent / "data" / "pipeline" / "vault_seed.csv"
    if seed.exists():
        import csv
        vault = {r["real_value"]: r["pseudonym"] for r in csv.DictReader(open(seed)) if r["kind"] == "customer"}
        refs = [re.sub(r'"(C-\d+)": "(R-\w+)"', lambda m: f'"{m[1]}": "{vault.get(m[1], m[2])}"', x) for x in refs]
    all_refs = [f'"{c}": "{r}"' for c, r in story] + refs
    body = ["// GENERATED by gen_population.py: the bank's background population, 90 customers besides the ten story",
            "// customers in data_story.bal. Do not edit by hand; change the generator and run it again.",
            "",
            "function populationCustomers() returns map<Customer> => {", ",\n".join(customers), "};",
            "",
            "function populationCards() returns map<Card> => {", ",\n".join(cards), "};",
            "",
            "function populationCardTxns() returns map<CardTxn[]> => {", ",\n".join(txns), "};",
            "",
            "// Every customer, the ten story customers first.",
            "function seedCustomers() returns map<Customer> {",
            "    map<Customer> all = storyCustomers();",
            "    foreach [string, Customer] [k, v] in populationCustomers().entries() {",
            "        all[k] = v;",
            "    }",
            "    return all;",
            "}",
            "",
            "function seedCards() returns map<Card> {",
            "    map<Card> all = storyCards();",
            "    foreach [string, Card] [k, v] in populationCards().entries() {",
            "        all[k] = v;",
            "    }",
            "    return all;",
            "}",
            "",
            "function seedCardTxns() returns map<CardTxn[]> {",
            "    map<CardTxn[]> all = storyCardTxns();",
            "    foreach [string, CardTxn[]] [k, v] in populationCardTxns().entries() {",
            "        all[k] = v;",
            "    }",
            "    return all;",
            "}",
            "",
            "// Pseudonyms for every customer: the story customers' (storyRefs in data_story.bal) and the population's.",
            "// The agent's data shows only these; the workflow turns one back into a customer (GET /refs/{ref}).",
            "final map<string> & readonly customerRefs = {",
            "    " + ",\n    ".join(", ".join(all_refs[i:i + 5]) for i in range(0, len(all_refs), 5)),
            "};", ""]
    (HERE / "data_population.bal").write_text("\n".join(body))
    (HERE / "population_extra.json").write_text(json.dumps(extra, indent=1) + "\n")
    n = sum(t.count("tx(") for t in txns)
    print(f"{len(customers)} customers, {n} card transactions -> data_population.bal, population_extra.json")
    print({k: sum(1 for v in extra.values() if v["archetype"] == k) for k, _ in PLAN})


if __name__ == "__main__":
    main()
