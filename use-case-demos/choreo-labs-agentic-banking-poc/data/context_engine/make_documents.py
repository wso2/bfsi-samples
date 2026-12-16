#!/usr/bin/env python3
"""Writes the Context Engine's document feeds (the data ingestion layer's "Context Engine feeds"):

    C2 Documents   documents/c2/  full documents the agent can quote when it explains an offer: each promotion's
                                  terms and conditions (S4), each card's product terms (S3), the bank's offer policy
    C3 Ownership   documents/c3/  which department owns each dataset, and whom to contact about it

C1 (customer records) is not here: the engine reads it from the department databases with its PostgreSQL
connector. run-local.sh uploads these files to two file sources, "documents" and "ownership".

    python3 make_documents.py
"""
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
RAW = HERE.parent / "raw" / "api"
OUT = HERE / "documents"
DAY = {"MON": "Monday", "TUE": "Tuesday", "WED": "Wednesday", "THU": "Thursday", "FRI": "Friday", "SAT": "Saturday",
       "SUN": "Sunday"}


def lkr(v):
    return f"LKR {v:,.0f}"


def promotion_terms(p):
    rows = []
    for t in p["tiers"]:
        benefit = (f"{t['discount_pct']:g}% off the bill" if t.get("discount_pct") is not None
                   else f"{lkr(t['max_discount_per_bill_lkr'])} off the bill")
        rows.append(f"| {t['network'].title()} {t['tier'].title()} {t['card_type'].title()} | {benefit} | "
                    f"{lkr(t['min_bill_lkr']) if t.get('min_bill_lkr') else 'none'} | "
                    f"{lkr(t['max_discount_per_bill_lkr']) if t.get('max_discount_per_bill_lkr') and t.get('discount_pct') is not None else '-'} |")
    days = ", ".join(DAY[d] for d in p["days_of_week"])
    return f"""# Promotion terms and conditions: {p['promo_id']}

Owner: Cards Marketing and Partnerships. Merchant: {p['merchant_brand']} ({', '.join(p['merchant_ids'])}, MCC {p.get('mcc') or 'any'}).

## The offer

{p.get('terms_text') or ''}

- Valid from {p['valid_from']} to {p['valid_to']}, on {days}.
- Where: {p['channel'].replace('_', ' ').lower()}.
- Funded by: {p['funded_by'].lower()}.

## Cards that get the offer

| Card | Benefit | Minimum bill | Maximum discount per bill |
|---|---|---|---|
{chr(10).join(rows)}

A card not listed here does not get the offer. The discount applies to the total bill of one purchase made with
the card, at an outlet of the merchant named above; other outlet types and brands of the same group are excluded
unless listed. The bank may change or withdraw the offer; the merchant's own terms also apply.
"""


def product(api):
    """One product from the CMS product API (GET /cms/v1/products), in the curated product table's words."""
    return {"product_id": api["productCode"], "name": api["name"], "network": api["network"], "tier": api["tier"],
            "card_type": api["cardType"], "annual_fee_lkr": api["annualFee"]["amount"],
            "min_monthly_income_lkr": api["minMonthlyIncome"]["amount"], "active_from": api["activeFrom"],
            "active_to": api.get("activeTo")}


def product_terms(p):
    return f"""# Product terms: {p['name']} ({p['product_id']})

Owner: Card Centre.

- Network: {p['network'].title()}. Tier: {p['tier'].title()} (tiers from low to high: Classic, Gold, Platinum, Infinite). Type: {p['card_type'].title()}.
- Annual fee: {lkr(p['annual_fee_lkr'])}. First year free for customers the bank pre-approves for an upgrade.
- Eligibility: a monthly income of at least {lkr(p['min_monthly_income_lkr'])}, no missed payment in the last 12 months, and at least
  three years with the bank for an upgrade. The bank's card system makes the final eligibility decision.
- Available since {p['active_from']}{'' if not p.get('active_to') else ', until ' + p['active_to']}.
- Upgrading keeps the card account and its limit review history; the new card is issued with a new number.
"""


OFFER_POLICY = """# Card offer policy

Owner: Cards Marketing and Partnerships, with Compliance.

1. **Only customers who agreed.** An offer is sent only on a channel the customer consented to (marketing SMS,
   push or email), and never while do-not-disturb is on. Consent is read live from the CRM consent register at
   the moment of sending and is not stored anywhere else.
2. **One offer, then wait.** A customer who declines an offer, or doesn't reply, is not offered the same thing again
   for 90 days. A customer who took an offer up is not offered it again.
3. **Code checks every offer.** An AI agent may propose who an offer fits and why, but before anything reaches a
   customer, code checks the promotion's card rule, minimum bill and network, the customer's eligibility in the
   card system, and every saving figure. Savings are calculated, never estimated.
4. **The customer decides.** A card upgrade or a new card happens only after the customer accepts in the app.
5. **No personal data in analysis.** Analysis works on pseudonyms (R-xxxx customers, K-xxxx cards). Only an
   approved workflow may re-identify one customer, through the pseudonym vault, and every such call is audited.
6. **Measured.** Every offer and its outcome is recorded in the offer history; a control group may be held back to
   measure uplift.
"""

OWNERSHIP = """# Data ownership and contacts

Which department owns each dataset in the curated layers, and whom to contact about it.

| Dataset | Curated tables | Owner | Contact |
|---|---|---|---|
| Card master (S1) | cards.card | Card Centre | card-centre-data@bank.example |
| Posted card transactions (S2) | cards.card_transaction | Card Centre | card-centre-data@bank.example |
| Card product catalog (S3) | cards.product | Card Centre | card-products@bank.example |
| Merchant aliases (S7) | cards.merchant | Data team with Cards Marketing | merchant-aliases@bank.example |
| Promotions and tiers (S4) | marketing.promotion, marketing.promotion_tier | Cards Marketing and Partnerships | cards-marketing@bank.example |
| Offer history (S8) | marketing.offer_history | Cards Marketing and Partnerships | cards-marketing@bank.example |
| Customer master, CIF (S5) | core.customer | Core banking (Retail operations) | retail-ops-data@bank.example |
| Deposit accounts (S9) | core.account | Core banking (Retail operations) | retail-ops-data@bank.example |
| Account transactions (S10) | core.account_transaction | Core banking (Retail operations) | retail-ops-data@bank.example |
| Fixed deposits (S11) | core.fixed_deposit | Core banking (Retail operations) | retail-ops-data@bank.example |
| Standing orders (S12) | core.standing_order | Core banking (Retail operations) | retail-ops-data@bank.example |
| Loans (S13) | lending.loan | Credit and Lending | lending-data@bank.example |
| Loan repayments (S14) | lending.loan_repayment | Credit and Lending | lending-data@bank.example |
| Loan applications (S15) | lending.loan_application | Credit and Lending | lending-data@bank.example |
| Contact consent (S6) | not stored; read live | Customer Experience | cx-consent@bank.example |
| Pseudonym vault | vault.pseudonyms | Data platform team with Security | data-platform@bank.example |

The Context Engine holds every curated record above except transactions and repayments (S2, S10, S14) and consent (S6).
"""


def main():
    (OUT / "c2").mkdir(parents=True, exist_ok=True)
    (OUT / "c3").mkdir(parents=True, exist_ok=True)
    for p in json.loads((RAW / "marketing/v1/promotions.json").read_text())["promotions"]:
        (OUT / "c2" / f"promotion-terms-{p['promo_id']}.md").write_text(promotion_terms(p))
    for p in map(product, json.loads((RAW / "cms/v1/products.json").read_text())["products"]):
        (OUT / "c2" / f"product-terms-{p['product_id']}.md").write_text(product_terms(p))
    (OUT / "c2" / "card-offer-policy.md").write_text(OFFER_POLICY)
    (OUT / "c3" / "data-ownership.md").write_text(OWNERSHIP)
    print("Wrote", sorted(str(p.relative_to(HERE)) for p in OUT.rglob("*.md")))


if __name__ == "__main__":
    main()
