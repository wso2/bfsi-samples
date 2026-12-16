// card_upgrade: activities (each one durable and replay-safe).
//
// Campaign (promotion_insights_workflow.bal):  runInsightsAgent (the one card offer agent, then code checks)
// Case (card_upgrade_workflow.bal):             upgradeCard → checkQualifyingPurchase → closeCardCase

import ballerina/time;
import ballerina/workflow;
import insight_workflows.agents;
import insight_workflows.bank;
import insight_workflows.cases;
import insight_workflows.context_engine;
import insight_workflows.pii;
import insight_workflows.util;

configurable int habitWindowWeeks = 8;

// ---------- 1–3 · The card offer agent: one agent, one call ----------

# The agent gets only the new promotion's ID. It reads the offer and finds who it fits by writing and
# running its own read-only SQL on a masked view of the bank's data, then decides for each customer it found. Code then checks
# everything it said: the offer against the catalog, every ref against the bank, and every decision
# (card rule, minimum bill, network, eligibility from the bank, the numbers).
@workflow:Activity
public function runInsightsAgent(string campaignId, string promoId) returns CampaignFindings|error {
    CampaignFindings|error findings = campaignAgent(campaignId, promoId);
    if findings is error {
        // On the timeline only: the workflow retries the call (then asks a person), and stops the campaign only if
        // it fails for good (campaignStopped).
        cases:audit(campaignId, "CODE", "Agent call failed", string `The agent's answer could not be used: ${findings.message()}`);
    }
    return findings;
}

# The campaign stops: the agent step failed for good (after its retries and review). Says so on the campaign, so
# the UI stops waiting, and on the timeline.
@workflow:Activity
public function campaignStopped(string campaignId, string reason) returns boolean|error {
    failCampaignRun(campaignId, reason);
    cases:audit(campaignId, "CODE", "Campaign stopped", string `The agent's answer could not be used: ${reason}`);
    return true;
}

# Records that one customer's case couldn't be opened; the campaign carries on with the others.
@workflow:Activity
public function caseNotOpened(string campaignId, string customerId, string customerToken, string reason) returns boolean|error {
    setCampaignAction(campaignId, customerId, "Case not opened", ());
    cases:audit(campaignId, "WORKFLOW", "Case not opened", string `${customerToken}: ${reason}`);
    return true;
}

# Step 0 · Has the new promotion reached the Context Engine yet? On the first check it asks the curation
# integration to curate now. Returns true when the engine returns a passage about the promotion (or when
# there is no Context Engine). The workflow checks again on a durable timer until it does.
@workflow:Activity
public function promotionInContext(string campaignId, string promoId, int attempt) returns boolean|error {
    if !context_engine:enabled() {
        return true;
    }
    if attempt == 0 {
        context_engine:curateNow();
        cases:audit(campaignId, "WORKFLOW", "0 · Wait for the Context Engine",
            string `Offer ${promoId} goes Marketing → curated layer (marketing_curated) → Context Engine. The agent starts when the engine has it.`);
    }
    boolean|error found = context_engine:promotionIndexed(promoId);
    if found is error {
        if attempt % 8 == 0 {   // not on every check
            cases:audit(campaignId, "SYSTEM", "Context Engine not reachable", found.message());
        }
        return false;
    }
    if found {
        cases:audit(campaignId, "SYSTEM", "Context Engine ready", string `The engine returns offer ${promoId}${attempt > 0 ? string ` (after ${attempt} check${attempt == 1 ? "" : "s"})` : ""}.`);
    }
    return found;
}

# The campaign could not start: the promotion never reached the Context Engine.
@workflow:Activity
public function contextNotReady(string campaignId, string promoId) returns boolean|error {
    string why = string `Offer ${promoId} did not reach the Context Engine in time. Check curated_layers (GET /status) and the engine's marketing-curated source.`;
    failCampaignRun(campaignId, why);
    cases:audit(campaignId, "CODE", "Campaign stopped", why);
    return true;
}

function campaignAgent(string campaignId, string promoId) returns CampaignFindings|error {
    json[] past = check pastOffersByRef();
    json raw = check agents:runCampaign(campaignId, promoId, past, campaignDataMode(campaignId));
    json|error rawLog = raw.rawLog;
    json|error agentRun = raw.agentRun;
    setCampaignRawLog(campaignId, rawLog is json ? rawLog : [], agentRun is json ? agentRun : ());
    CampaignAgentAnswer answer = check raw.cloneWithType();

    // 1 · The offer as the agent read it, checked against the bank's catalog
    PromotionTerms promo = check toPromotionTerms(answer.promo);
    bank:PromotionNotice notice = check bank:getPromotionNotice(promoId);
    if promo.promoId != promoId {
        return error(string `The agent read ${promo.promoId}, not ${promoId}`);
    }
    if !(util:containsIgnoreCase(notice.merchant, promo.merchant) || util:containsIgnoreCase(promo.merchant, notice.merchant)) {
        return error(string `The agent read merchant ${promo.merchant}; the catalog says ${notice.merchant}`);
    }
    setCampaignOffer(campaignId, promo.summary);
    cases:audit(campaignId, "AGENT", "1 · Read the new promotion", string `Agent: ${promo.summary}`, answer.promo);
    cases:audit(campaignId, "CODE", "Check the promotion", string `Matches the bank's catalog entry ${promoId} (${notice.merchant}).`);

    // 2 · How the agent searched: questions to the Context Engine (over the department curated layers), or
    //     on the SQL path, the read-only queries it wrote on the bank's data platform
    string[] searches = from TargetSearch t in answer.searches select string `${t.criteria} → ${t.found}`;
    int population = answer.population ?: 0;
    string targeting = answer.reasoning ?: "";
    int n = answer.searches.length();
    boolean asked = false;
    foreach TargetSearch t in answer.searches {
        if t.question is string {
            asked = true;
        }
    }
    setCampaignTargets(campaignId, population, searches, targeting);
    string how = asked
        ? string `The agent asked the Context Engine ${n} question${n == 1 ? "" : "s"} over the Cards, Marketing and Core banking curated layers`
        : string `The agent planned and ran ${n} SQL quer${n == 1 ? "y" : "ies"} of its own on the bank's data`;
    cases:audit(campaignId, "AGENT", "2 · Find target customers",
        string `${how} (${population} cardholders). ${answer.decisions.length()} customer(s) shortlisted. ${targeting}`,
        answer.searches.toJson());
    foreach TargetSearch t in answer.searches {
        string? question = t.question;
        if question is string {
            cases:audit(campaignId, "AGENT", "Agent's question", string `${t.criteria} → ${foundText(t.found, "passage")}`, {question});
        } else {
            cases:audit(campaignId, "AGENT", "Agent's query", string `${t.criteria} → ${foundText(t.found, "row")}`, {sql: t.sql ?: ""});
        }
    }

    // 3 · Each decision: code turns the ref into a customer through the bank, then checks the decision
    Assessment[] results = [];
    string[] unknown = [];
    string[] seenRefs = [];
    foreach AgentDecision d in answer.decisions {
        if seenRefs.indexOf(d.ref) is int {
            continue;
        }
        seenRefs.push(d.ref);
        TargetCustomer|error e = targetForRef(d.ref, promo);
        if e is error {
            unknown.push(d.ref);
            continue;
        }
        string who = e.card.customerToken;
        string cardName = string `${e.card.network} ${e.card.tier}`;
        GapDecision decision = {status: d.status, promoId: d.promoId ?: promo.promoId, merchant: d.merchant ?: promo.merchant,
            requiredCard: d.requiredCard, upgradeEligible: (), perVisitSaving: d.perVisitSaving, monthlySaving: d.monthlySaving,
            customerMessage: d.customerMessage ?: "", reasoning: d.reasoning ?: "", evidence: d.evidence ?: [], confidence: d.confidence ?: 0d};
        cases:audit(campaignId, "AGENT", string `3 · Agent · ${who} (${cardName})`, string `${d.status}: ${decision.reasoning}`, decision.toJson());
        decision = check verifyGapDecision(campaignId, e.card, e.habits, [promo], decision);
        results.push({customerId: e.customerId, customerToken: who, card: cardName, decision});
        Habit? habit = e.habits.length() > 0 ? e.habits[0] : ();
        string? habitLine = habit is Habit
            ? string `${habit.merchant} on ${habit.usualDay}s · ${habit.visitsLast8Weeks} visits in 8 weeks · typical bill ${util:lkr(habit.typicalBill)}`
            : ();
        addCampaignRow(campaignId, {customerId: e.customerId, card: cardName, status: decision.status,
            reasoning: decision.reasoning, action: decision.status == "NO_MATCH" ? "Nothing sent" : "Opening a case…", caseId: (),
            customerToken: who, requiredCard: decision.requiredCard, monthlySaving: decision.monthlySaving, habit: habitLine});
    }
    if unknown.length() > 0 {
        cases:audit(campaignId, "CODE", "Guardrail", string `Dropped ${unknown.length()} ref(s) that are not customers at the bank: ${string:'join(", ", ...unknown)}.`);
    }
    int gaps = results.filter(a => a.decision.status == "GAP").length();
    int switches = results.filter(a => a.decision.status == "SWITCH").length();
    int fits = results.filter(a => a.decision.status == "QUALIFIES").length();
    int skipped = population - results.length();
    cases:audit(campaignId, "CODE", "Verdicts after code checks",
        string `${results.length()} shortlisted customers: ${gaps} need an upgrade (GAP), ${switches} need a card on another network (SWITCH), ${fits} already qualify, ${results.length() - gaps - switches - fits} no match. ${skipped < 0 ? 0 : skipped} customer(s) were never sent to the AI.`);
    return {promo, assessments: results};
}

# The offer terms from the agent's answer (only the known keys; the agent may add others).
function toPromotionTerms(json p) returns PromotionTerms|error {
    map<json> m = check p.ensureType();
    map<json> known = {};
    foreach string k in ["promoId", "merchant", "days", "minSpend", "eligibleCards", "discountPct",
            "maxDiscountPerBill", "flatDiscount", "summary"] {
        known[k] = m[k];
    }
    return known.cloneWithType();
}

# A pseudonymous ref from the agent → the customer, through the bank (workflow only), masked as tokens.
# Code works out the habit itself from the customer's raw card transactions, to check the agent against.
function targetForRef(string ref, PromotionTerms promo) returns TargetCustomer|error {
    string customerId = check bank:customerForRef(ref);
    bank:Card card = check bank:getCard(customerId);
    bank:CardTxn[] txns = check bank:getCardTxns(customerId);
    return {
        customerId,
        card: {
            customerToken: pii:tokenize("CUST", customerId),
            cardToken: pii:tokenize("CARD", card.cardId),
            network: card.network,
            tier: card.tier,
            cardType: card.cardType
        },
        habits: habitFromTxns(txns, promo)
    };
}

# Code's own reading of a customer's habit at the promotion's merchant, from their raw card transactions:
# the statement strings that carry the brand, the most usual weekday, and the typical bill on that day.
function habitFromTxns(bank:CardTxn[] txns, PromotionTerms promo) returns Habit[] {
    string brand = brandOf(promo.merchant);
    bank:CardTxn[] hits = from bank:CardTxn t in txns
        where util:containsIgnoreCase(t.merchantRaw, brand)
        select t;
    if hits.length() == 0 {
        return [];
    }
    map<int> dayCount = {};
    foreach bank:CardTxn t in hits {
        dayCount[t.weekday] = (dayCount[t.weekday] ?: 0) + 1;
    }
    string usualDay = "";
    int best = 0;
    foreach [string, int] [d, n] in dayCount.entries() {
        if n > best {
            usualDay = d;
            best = n;
        }
    }
    bank:CardTxn[] onDay = from bank:CardTxn t in hits
        where t.weekday == usualDay
        select t;
    decimal total = 0;
    decimal lowest = onDay[0].amount;
    foreach bank:CardTxn t in onDay {
        total += t.amount;
        if t.amount < lowest {
            lowest = t.amount;
        }
    }
    return [{merchant: promo.merchant, category: "", usualDay, visitsLast8Weeks: onDay.length(),
        typicalBill: (total / <decimal>onDay.length()).round(), lowestBill: lowest}];
}

# The brand word of a merchant name ("FreshLane Market" → "FreshLane").
function brandOf(string merchant) returns string {
    string[] parts = util:words(merchant);
    return parts.length() > 0 ? parts[0] : merchant;
}

function noMatch(string reason) returns GapDecision => {
    status: "NO_MATCH", promoId: (), merchant: (), requiredCard: (), upgradeEligible: (),
    perVisitSaving: (), monthlySaving: (), customerMessage: "", reasoning: reason, evidence: [], confidence: 1
};

# Earlier card offers and how they ended (the learning loop), keyed by the customers' pseudonymous refs.
# The agent never sees customer or case IDs.
function pastOffersByRef() returns json[]|error {
    map<PastOffer[]> byCustomer = {};
    foreach json item in cases:recentFeedback() {
        if item is map<json> && item["offerType"] == "CARD_UPGRADE" {
            json cid = item["customerId"];
            if cid is string {
                map<json> masked = item.clone();
                _ = masked.removeIfHasKey("caseId");
                _ = masked.removeIfHasKey("customerId");
                PastOffer|error p = masked.cloneWithType();
                if p is PastOffer {
                    PastOffer[] list = byCustomer[cid] ?: [];
                    list.push(p);
                    byCustomer[cid] = list;
                }
            }
        }
    }
    json[] out = [];
    foreach [string, PastOffer[]] [customerId, offers] in byCustomer.entries() {
        string|error ref = bank:refForCustomer(customerId);
        if ref is string {
            out.push({ref, offers: offers.toJson()});
        }
    }
    return out;
}

# Code double-checks the agent: the decision must match the promotion's card rule, the habit must
# really fit, the customer must really be eligible, and every number is recalculated by code.
function verifyGapDecision(string caseId, CardProfile card, Habit[] habits, PromotionTerms[] promos,
        GapDecision decision) returns GapDecision|error {
    string who = card.customerToken + ": ";
    if decision.status == "NO_MATCH" {
        return decision;
    }
    if decision.confidence < minConfidence() {
        cases:audit(caseId, "CODE", "Guardrail", who + string `Agent confidence ${decision.confidence} is below ${minConfidence()}. No customer contact.`);
        decision.status = "NO_MATCH";
        return decision;
    }

    PromotionTerms? promo = ();
    foreach PromotionTerms p in promos {
        if p.promoId == decision.promoId {
            promo = p;
        }
    }
    if promo is () {
        cases:audit(caseId, "CODE", "Guardrail", who + "Agent named a promotion that does not exist. Treated as no match.");
        decision.status = "NO_MATCH";
        return decision;
    }

    Habit? habit = ();
    foreach Habit h in habits {
        if util:equalsIgnoreCase(h.merchant, promo.merchant) || util:containsIgnoreCase(h.merchant, promo.merchant)
                || util:containsIgnoreCase(promo.merchant, h.merchant) {
            habit = h;
        }
    }
    if habit is () {
        cases:audit(caseId, "CODE", "Guardrail", who + "Agent's match is not backed by the customer's transactions. Treated as no match.");
        decision.status = "NO_MATCH";
        return decision;
    }
    if promo.days.indexOf(habit.usualDay) is () {
        cases:audit(caseId, "CODE", "Guardrail", who + "The habit's usual day is not a promotion day. Treated as no match.");
        decision.status = "NO_MATCH";
        return decision;
    }
    if habit.typicalBill < (promo.minSpend ?: 0d) {
        cases:audit(caseId, "CODE", "Guardrail", who + string `Typical bill ${util:lkr(habit.typicalBill)} is below the offer's minimum ${util:lkr(promo.minSpend ?: 0d)}. Treated as no match.`);
        decision.status = "NO_MATCH";
        return decision;
    }

    // Card rule, read by code: already eligible, an upgrade on the same network, or a switch to another network
    string expected = cardQualifies(card, promo) ? "QUALIFIES" : networkAccepted(card, promo) ? "GAP" : "SWITCH";
    if decision.status != expected {
        cases:audit(caseId, "CODE", "Guardrail", who + string `Agent said ${decision.status}; the card rule says ${expected}. Using ${expected}.`);
        decision.status = expected;
    }

    if expected == "GAP" || expected == "SWITCH" {
        string requiredCard = decision.requiredCard ?: string `${card.network} Platinum`;
        string? targetNetwork = networkFromCardName(requiredCard);
        if expected == "GAP" && !util:containsIgnoreCase(requiredCard, card.network) {
            cases:audit(caseId, "CODE", "Guardrail", who + string `The offer needs a ${requiredCard}; an upgrade keeps the ${card.network} network. No offer sent.`);
            decision.status = "NO_MATCH";
            return decision;
        }
        CardProfile proposed = card.clone();
        proposed.network = targetNetwork ?: card.network;
        proposed.tier = tierFromCardName(requiredCard);
        if expected == "SWITCH" && (targetNetwork is () || targetNetwork == card.network.toUpperAscii()
                || !cardQualifies(proposed, promo)) {
            cases:audit(caseId, "CODE", "Guardrail", who + string `Agent proposed ${requiredCard}, which this offer does not accept. No offer sent.`);
            decision.status = "NO_MATCH";
            return decision;
        }
        string targetTier = tierFromCardName(requiredCard);
        string label = expected == "SWITCH" ? string `a new ${requiredCard}` : targetTier;
        bank:UpgradeEligibility e = check bank:checkUpgradeEligibility(check pii:detokenize(card.customerToken), targetTier,
            expected == "SWITCH" ? targetNetwork : ());
        if !e.eligible {
            cases:audit(caseId, "CODE", "Upgrade eligibility", who + string `Not eligible for ${label}: ${e.reason}. No offer sent.`);
            decision.status = "NO_MATCH";
            decision.reasoning = string `Needs ${requiredCard}, but the bank says not eligible: ${e.reason}.`;
            return decision;
        }
        decision.upgradeEligible = true;
        decision.requiredCard = requiredCard;
        cases:audit(caseId, "CODE", "Upgrade eligibility", who + string `Eligible for ${label}: ${e.reason}.`);
    }

    // Numbers always from code
    SavingEstimate s = estimatePromoSaving(habit.typicalBill, promo.discountPct ?: 0d,
        promo.maxDiscountPerBill ?: 0d, promo.minSpend ?: 0d, 4);
    if decision.monthlySaving != s.perMonth {
        cases:audit(caseId, "CODE", "Guardrail", who + string `Saving recalculated by code: ${util:lkr(s.perMonth)} a month (${s.basis}).`);
    }
    // What the customer reads always comes from code, never from the model: the agent reads data that could carry
    // injected text, and its own wording is kept only in the audit trail.
    decision.customerMessage = expected == "SWITCH"
        ? string `you shop at ${promo.merchant} most ${habit.usualDay}s. This month's offer saves up to ${util:lkr(s.perVisit)} a visit, but it's only for ${decision.requiredCard ?: "another card"} holders. You're pre-approved for one, with no annual fee in the first year.`
        : expected == "GAP"
            ? string `you shop at ${promo.merchant} most ${habit.usualDay}s. This month's offer saves up to ${util:lkr(s.perVisit)} a visit, but it needs a ${decision.requiredCard ?: "higher-tier card"}. You're pre-approved for a free upgrade.`
            : string `you shop at ${promo.merchant} most ${habit.usualDay}s. Pay with your card there this month and save up to ${util:lkr(s.perVisit)} a visit.`;
    decision.perVisitSaving = s.perVisit;
    decision.monthlySaving = s.perMonth;
    return decision;
}

// ---------- Act ----------

@workflow:Activity
public function upgradeCard(string caseId, string customerId, string requiredCard, boolean switching) returns UpgradeResult|error {
    string tier = tierFromCardName(requiredCard);
    // The case ID is the idempotency key: if the bank applied the change but the response was lost, the retry gets
    // the same card back instead of a second change.
    bank:Card card = check bank:upgradeCard(customerId, tier, switching ? networkFromCardName(requiredCard) : (), caseId);
    if switching {
        cases:audit(caseId, "SYSTEM", "New card issued", string `Card system issued a ${card.network} ${card.tier} (${card.maskedPan}) to replace the customer's previous card.`);
    } else {
        cases:audit(caseId, "SYSTEM", "Card upgraded", string `Card system upgraded the card to ${card.network} ${card.tier}.`);
    }
    return {newTier: card.tier, upgradedAt: time:utcToString(time:utcNow())};
}

// ---------- Observe the outcome ----------

@workflow:Activity
public function checkQualifyingPurchase(string caseId, string customerId, PromotionTerms promo, string sinceIso) returns PurchaseCheck|error {
    time:Utc since = check time:utcFromString(sinceIso);
    bank:CardTxn[] newer = [];
    foreach bank:CardTxn t in check bank:getCardTxns(customerId) {
        time:Utc|error at = time:utcFromString(t.postedAt);
        if at is time:Utc && time:utcDiffSeconds(at, since) > 0d {
            newer.push(t);
        }
    }
    if newer.length() == 0 {
        cases:audit(caseId, "WORKFLOW", "Watching for a qualifying purchase", "No new card purchases yet.");
        return {found: false, merchantRaw: (), amount: (), saved: ()};
    }
    // Code matches the statement string on the brand ("POS 4421 FRESHLANE MKT NUGEGODA 03" → FreshLane).
    string brand = brandOf(promo.merchant);
    foreach bank:CardTxn t in newer {
        boolean merchantOk = util:containsIgnoreCase(t.merchantRaw, brand);
        boolean dayOk = !(promo.days.indexOf(t.weekday) is ());
        boolean spendOk = t.amount >= (promo.minSpend ?: 0d);
        if merchantOk && dayOk && spendOk {
            SavingEstimate s = estimatePromoSaving(t.amount, promo.discountPct ?: 0d, promo.maxDiscountPerBill ?: 0d,
                promo.minSpend ?: 0d, 1);
            cases:audit(caseId, "CODE", "Qualifying purchase", string `${t.merchantRaw} ${util:lkr(t.amount)} on ${t.weekday}. Discount ${util:lkr(s.perVisit)}.`);
            return {found: true, merchantRaw: t.merchantRaw, amount: t.amount, saved: s.perVisit};
        }
    }
    cases:audit(caseId, "WORKFLOW", "Watching for a qualifying purchase", string `${newer.length()} new purchase(s), none qualifying yet.`);
    return {found: false, merchantRaw: (), amount: (), saved: ()};
}

// ---------- 4 · Campaign summary ----------

@workflow:Activity
public function finishInsights(string campaignId, int casesOpened) returns boolean|error {
    completeCampaignRun(campaignId);
    cases:audit(campaignId, "WORKFLOW", "Insights done", string `${casesOpened} case(s) opened. Each one now runs on its own: reminder, or upgrade offer → wait → upgrade → saving.`);
    cases:updateCase(campaignId, "COMPLETED", string `${casesOpened} case(s) opened`);
    return true;
}

// ---------- Close and remember ----------

# Closes the case and remembers how it ended, so the next campaign for this customer can learn from it.
@workflow:Activity
public function closeCardCase(string caseId, string customerId, GapDecision decision, string outcome, string summary)
        returns boolean|error {
    cases:audit(caseId, "WORKFLOW", "Case closed", summary);
    cases:updateCase(caseId, "COMPLETED", outcome);
    cases:recordFeedback({
        caseId,
        customerId,
        offerType: "CARD_UPGRADE",
        promoId: decision.promoId,
        merchant: decision.merchant,
        requiredCard: decision.requiredCard,
        outcome,
        closedAt: time:utcToString(time:utcNow())
    });
    cases:audit(caseId, "CODE", "Remember outcome", string `Outcome ${outcome} saved. The agent sees it in the next campaign for this customer.`);
    return true;
}

// "3 row(s)" for a count; the agent's own words when it wrote a sentence instead.
isolated function foundText(int|string found, string unit) returns string =>
    found is int ? string `${found} ${unit}(s)` : found;
