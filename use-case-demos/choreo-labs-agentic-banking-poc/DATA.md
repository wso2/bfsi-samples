# The demo data

Everything here is **synthetic**. The people, phone numbers, national ID numbers, card numbers, accounts and
merchants are made up, and every brand is fictional. Any resemblance to a real person or company is unintended.

- Phone numbers start `+94 00`, which no Sri Lankan number does.
- National ID numbers keep the real format (birth year and day of the year, which the data uses for age and sex)
  with the serial `0000`.
- Card numbers use the prefixes `9901`–`9904` (Nova) and `9951`–`9952` (Orbit), which no real card scheme uses.
  They are Luhn-valid so the masking and checks behave as with real ones.
- Merchants: FreshLane Market and FreshLane Express (supermarkets), GreenBasket, Homemart, Palmgrove Hotels,
  TukGo Food, SwiftRide, Meridian Fuel, Threadline, Signal Telecom, Island Tiles. Card networks: Nova, Orbit.
  Their logos in the web pages are simple marks drawn for this demo.

## The story

Horizon Bank has 100 cardholders: 10 story customers (`bank/data_story.bal`, Kavin among them) and 90 generated
ones (`bank/gen_population.py`). Each has a shopping habit: Saturday FreshLane regulars on every card tier, Saturday
shoppers under the minimum bill, FreshLane shoppers on other days, Homemart and GreenBasket shoppers, weekday TukGo
Food orders, plus everyday spend. The FreshLane Saturday promotion is meant to find the regulars whose card doesn't
qualify.

## How it's made, and how to change it

Both generators are deterministic (fixed seed): the same data every run. The generated files are committed, so a
clone runs without generating anything.

```bash
python3 bank/gen_population.py               # 90 customers → bank/data_population.bal, bank/population_extra.json
python3 data/raw_sources/generate_raw.py     # the source systems' raw files → data/raw/
python3 data/context_engine/make_documents.py  # promotion and product terms, policy, ownership → data/context_engine/documents/
```

Run them in that order after changing the story, then `./reset.sh && ./run.sh`.

The raw files are in each source system's own format (Finacle extracts, the card system's fixed-width postings,
API JSON). The pipeline (`data/pipeline/curate.py`) checks them, replaces identities with pseudonyms (the vault),
bands and masks, and loads the curated department databases. The agent only ever sees pseudonyms (`R-xxxx`).
