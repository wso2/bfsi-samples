// card_upgrade: deterministic checks the workflow runs on the agent's finding.
// Rule: agents reason, code calculates and decides. The agent itself (and its copy of
// estimatePromoSaving as a tool) runs in Choreo Agent Manager: see agent/card_offer_agent/.

import insight_workflows.util;

# Estimates what a promotion is worth to the customer, from their typical bill.
#
# + typicalBill - the customer's usual bill at that merchant on the promotion day, in LKR
# + discountPct - the promotion's discount percentage (e.g. 20 for 20%)
# + maxDiscountPerBill - the cap per bill in LKR, or 0 if there is no cap
# + minSpend - the minimum bill in LKR, or 0 if there is none
# + visitsPerMonth - how many qualifying visits a month (4 for a weekly habit)
# + return - saving per visit and per month, with the basis of the calculation
isolated function estimatePromoSaving(decimal typicalBill, decimal discountPct, decimal maxDiscountPerBill,
        decimal minSpend, int visitsPerMonth) returns SavingEstimate {
    if typicalBill < minSpend {
        return {perVisit: 0, perMonth: 0, basis: string `Typical bill ${util:lkr(typicalBill)} is below the minimum ${util:lkr(minSpend)}`};
    }
    decimal perVisit = typicalBill * discountPct / 100;
    string basis = string `${discountPct}% of a typical ${util:lkr(typicalBill)} bill`;
    if maxDiscountPerBill > 0d && perVisit > maxDiscountPerBill {
        perVisit = maxDiscountPerBill;
        basis = string `${discountPct}% capped at ${util:lkr(maxDiscountPerBill)} per bill`;
    }
    perVisit = perVisit.round();
    return {perVisit, perMonth: perVisit * <decimal>visitsPerMonth, basis: basis + string ` × ${visitsPerMonth} visits a month`};
}

# Code's own reading of a card-eligibility line such as "Nova Platinum or Nova Infinite credit card".
# Used to double-check the agent's QUALIFIES / GAP decision.
isolated function cardQualifies(CardProfile card, PromotionTerms promo) returns boolean {
    string network = card.network.toLowerAscii();
    string tier = card.tier.toLowerAscii();
    string[] networks = ["nova", "orbit", "lumen"];
    string[] tiers = ["classic", "gold", "platinum", "infinite", "signature"];
    foreach string line in promo.eligibleCards {
        string s = line.toLowerAscii();
        boolean namesNetwork = util:includesAny(s, networks);
        boolean namesTier = util:includesAny(s, tiers);
        boolean networkOk = !namesNetwork || s.includes(network);
        boolean tierOk = !namesTier || s.includes(tier) || s.includes("all ");
        boolean typeOk = !s.includes("debit") || s.includes(card.cardType.toLowerAscii());
        if networkOk && tierOk && typeOk {
            return true;
        }
    }
    return false;
}

# The tier word in a card name such as "Nova Platinum" → "PLATINUM".
isolated function tierFromCardName(string cardName) returns string {
    string s = cardName.toLowerAscii();
    if s.includes("infinite") {
        return "INFINITE";
    }
    if s.includes("signature") {
        return "SIGNATURE";
    }
    if s.includes("platinum") {
        return "PLATINUM";
    }
    if s.includes("gold") {
        return "GOLD";
    }
    return "PLATINUM";
}

# The network in a card name such as "Nova Platinum Credit" → "NOVA". () when the name has none.
isolated function networkFromCardName(string cardName) returns string? {
    string s = cardName.toLowerAscii();
    foreach string n in ["nova", "orbit", "lumen"] {
        if s.includes(n) {
            return n.toUpperAscii();
        }
    }
    return ();
}

# Whether any of the promotion's eligible cards is on the customer's network (or names no network).
# No → only a card on another network gets the offer: a SWITCH, not an upgrade.
isolated function networkAccepted(CardProfile card, PromotionTerms promo) returns boolean {
    string network = card.network.toLowerAscii();
    foreach string line in promo.eligibleCards {
        string s = line.toLowerAscii();
        if !util:includesAny(s, ["nova", "orbit", "lumen"]) || s.includes(network) {
            return true;
        }
    }
    return false;
}
