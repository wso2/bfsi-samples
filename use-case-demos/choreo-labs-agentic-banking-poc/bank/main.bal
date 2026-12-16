import ballerina/http;
import ballerina/log;
import ballerina/time;
import ballerina/uuid;

configurable int port = 8081;

// Who calls what:
//   the workflow (insight_workflows) → every API below
//   the workflow also maps pseudonyms ↔ customers: GET /refs/{ref}, GET /customers/{id}/ref
//   the card agent → only the data platform (db.bal): a read-only SQL view of the bank's ecosystem,
//       masked tables, pseudonyms only:   GET /data/catalog   POST /data/query {sql}
//   marketing (demo UI, through the workflow service) → POST /promotions/notices (publish an offer)
// Behind an API gateway, /data/* would sit behind a data:query scope and everything else behind the
// workflow's scopes, so the agent's token couldn't reach the operational APIs or change a card.

// In-memory state. Reset with POST /admin/reset.
map<Customer> customers = seedCustomers();
map<Card> cards = seedCards();
# Upgrades already applied, by idempotency key: a retried request gets the same card back instead of a second change.
map<Card> upgradesByKey = {};
map<CardTxn[]> cardTxns = seedCardTxns();
map<Notification[]> notifications = {};
map<AccountTxn[]> accountTxns = seedAccountTxns();
map<FixedDeposit[]> deposits = seedDeposits();
map<ContactNote[]> contactNotes = seedContactNotes();
map<LoanApplication[]> loanApplications = {};
// The four November promotions start out published unless publishSeedPromotions is false (an empty catalog, so
// Marketing publishes every promotion itself during the demo). Reset keeps the same choice.
configurable boolean publishSeedPromotions = true;
PromotionNotice[] promotionNotices = publishSeedPromotions ? seedPromotions() : [];

// The whole month as one notice (kept for GET /promotions/current).
function currentPromotions() returns PromotionsDoc => {
    month: "November 2026",
    text: "NOVEMBER 2026 CARD OFFERS\n\n" + string:'join("\n\n", ...(from PromotionNotice n in promotionNotices select n.text))
        + "\n\nTerms and conditions apply. Discounts are applied at the point of sale."
};

function init() {
    log:printInfo(string `Mock bank listening on http://localhost:${port}`);
}

function notFound(string kind, string id) returns http:NotFound {
    http:NotFound res = {body: {message: string `Unknown ${kind}: ${id}`}};
    return res;
}

function matchesKeyword(string query, string[] keywords) returns boolean {
    foreach string k in keywords {
        if query.includes(k) || k.includes(query) {
            return true;
        }
    }
    return false;
}

function tierRank(string tier) returns int {
    match tier.toUpperAscii() {
        "CLASSIC" => {
            return 1;
        }
        "GOLD" => {
            return 2;
        }
        "PLATINUM" => {
            return 3;
        }
        "INFINITE" => {
            return 4;
        }
    }
    return 0;
}

function checkEligibility(Customer cust, Card card, string target, string? targetNetwork = ()) returns UpgradeEligibility {
    boolean switching = targetNetwork is string && targetNetwork.toUpperAscii() != card.network;
    string reason = string `${cust.tenureYears} years with the bank and no missed card payments in 12 months`;
    boolean eligible = true;
    if tierRank(target) == 0 {
        eligible = false;
        reason = "Unknown card tier";
    } else if !switching && tierRank(card.tier) >= tierRank(target) {
        eligible = false;
        reason = string `Card is already ${card.tier}`;
    } else if cust.tenureYears < 3 {
        eligible = false;
        reason = "Needs at least 3 years with the bank";
    } else if card.missedPayments12m > 0 {
        eligible = false;
        reason = "Missed a card payment in the last 12 months";
    }
    UpgradeEligibility result = {customerId: cust.customerId, targetTier: target, eligible, reason};
    return result;
}

service / on new http:Listener(port) {

    // ---------- Customers ----------
    // ---------- The data platform (the card agent's two tools; see db.bal) ----------
    // What data the bank has and how it looks. The agent reads this, then writes its own queries.
    resource function get data/catalog() returns string {
        return DATA_CATALOG;
    }

    // One read-only SELECT over the masked tables. The agent plans the query; the database does the work.
    resource function post data/query(QueryRequest req) returns QueryResult {
        return runAgentQuery(req.sql);
    }

    // Pseudonym → customer. For the workflow only (it opens the cases); not in the agent's scope.
    resource function get refs/[string ref]() returns RefLookup|http:NotFound {
        foreach [string, string] [id, r] in customerRefs.entries() {
            if r == ref {
                return {ref, customerId: id};
            }
        }
        return notFound("ref", ref);
    }

    // Customer → pseudonym. For the workflow only (it keys past outcomes by ref for the agent).
    resource function get customers/[string customerId]/ref() returns RefLookup|http:NotFound {
        string? r = customerRefs[customerId];
        if r is () {
            return notFound("customer", customerId);
        }
        return {ref: r, customerId};
    }

    resource function get customers/[string customerId]() returns Customer|http:NotFound {
        Customer? c = customers[customerId];
        if c is () {
            return notFound("customer", customerId);
        }
        return c;
    }

    // ---------- Cards ----------
    resource function get cards/[string customerId]() returns Card|http:NotFound {
        Card? card = cards[customerId];
        if card is () {
            return notFound("customer", customerId);
        }
        return card;
    }

    resource function get cards/[string customerId]/transactions() returns CardTxn[]|http:NotFound {
        CardTxn[]? list = cardTxns[customerId];
        if list is () {
            return notFound("customer", customerId);
        }
        return list;
    }

    // Used by the demo control panel to simulate a new purchase.
    resource function post cards/[string customerId]/transactions(NewCardTxn req) returns CardTxn|http:NotFound {
        Card? card = cards[customerId];
        if card is () {
            return notFound("customer", customerId);
        }
        CardTxn txn = {
            txnId: "T-" + uuid:createType4AsString().substring(0, 8).toUpperAscii(),
            cardId: card.cardId,
            postedAt: req.postedAt,
            weekday: req.weekday,
            merchantRaw: req.merchantRaw,
            amount: req.amount,
            currency: "LKR"
        };
        CardTxn[] list = cardTxns[customerId] ?: [];
        list.push(txn);
        cardTxns[customerId] = list;
        dbStale = true;
        log:printInfo(string `New card transaction for ${customerId}: ${req.merchantRaw} LKR ${req.amount}`);
        return txn;
    }

    resource function get cards/[string customerId]/upgrade\-eligibility(string targetTier, string? targetNetwork) returns UpgradeEligibility|http:NotFound {
        Card? card = cards[customerId];
        Customer? cust = customers[customerId];
        if card is () || cust is () {
            return notFound("customer", customerId);
        }
        return checkEligibility(cust, card, targetTier.toUpperAscii(), targetNetwork);
    }

    resource function post cards/[string customerId]/upgrade(UpgradeRequest req) returns Card|http:NotFound {
        string? key = req.idempotencyKey;
        if key is string {
            Card? done = upgradesByKey[key];
            if done is Card {
                return done;
            }
        }
        Card? card = cards[customerId];
        if card is () {
            return notFound("customer", customerId);
        }
        string? network = req.targetNetwork;
        if network is string && network.toUpperAscii() != card.network {
            // Switch: the bank issues a new card on the other network, which replaces the old one.
            string target = network.toUpperAscii();
            string last4 = customerId.substring(customerId.length() - 4);
            Card switched = {...card};
            switched.cardId = string `CC-${target == "NOVA" ? "45" : "54"}-${last4}`;
            switched.maskedPan = string `${target == "NOVA" ? "4539" : "5425"} **** **** ${last4}`;
            switched.network = target;
            switched.tier = req.targetTier.toUpperAscii();
            cards[customerId] = switched;
            if key is string {
                upgradesByKey[key] = switched;
            }
            dbStale = true;
            log:printInfo(string `Card ${card.cardId} (${card.network}) replaced by ${switched.cardId} (${switched.network} ${switched.tier})`);
            return switched;
        }
        card.tier = req.targetTier.toUpperAscii();
        if key is string {
            upgradesByKey[key] = card.clone();
        }
        dbStale = true;
        log:printInfo(string `Card ${card.cardId} upgraded to ${card.tier}`);
        return card;
    }

    // ---------- Promotions ----------
    resource function get promotions/current() returns PromotionsDoc {
        return currentPromotions();
    }

    // Catalog search, used by the offer_reader agent as a tool (read-only).
    // merchant matches a brand or category word, e.g. "FreshLane Market" or "supermarket".
    resource function get promotions/notices(string? merchant, string? month) returns PromotionNotice[] {
        string q = (merchant ?: "").toLowerAscii().trim();
        return from PromotionNotice n in promotionNotices
            where (month is () || n.month == month)
                && (q == "" || n.merchant.toLowerAscii().includes(q) || matchesKeyword(q, n.keywords))
            select n;
    }

    // Marketing publishes a new offer. The workflow service then runs an insight sweep for it.
    resource function post promotions/notices(NewPromotion req) returns PromotionNotice {
        string id = req.promoId != "" ? req.promoId : string `PROMO-${promotionNotices.length() + 1}`;
        PromotionNotice n = {promoId: id, month: req.month, merchant: req.merchant, keywords: req.keywords, text: req.text};
        // Publishing the same ID again replaces the offer (no duplicates in the catalog).
        promotionNotices = from PromotionNotice p in promotionNotices where p.promoId != id select p;
        promotionNotices.push(n);
        dbStale = true;
        log:printInfo(string `New promotion published: ${id} (${req.merchant})`);
        return n;
    }

    // The offer the demo introduces (for the "Introduce promotion" button).
    resource function get promotions/sample() returns NewPromotion {
        return samplePromotion;
    }

    // One offer by ID. The workflow uses this to check every offer the agent names really exists.
    resource function get promotions/notices/[string promoId]() returns PromotionNotice|http:NotFound {
        foreach PromotionNotice n in promotionNotices {
            if n.promoId == promoId {
                return n;
            }
        }
        return notFound("promotion", promoId);
    }

    // ---------- Card products (catalog, read-only) ----------
    resource function get card\-products() returns CardProduct[] {
        return cardProducts;
    }

    // ---------- Notifications (customer app inbox) ----------
    resource function post notifications(NewNotification req) returns Notification {
        Notification n = {
            id: "N-" + uuid:createType4AsString().substring(0, 8).toUpperAscii(),
            customerId: req.customerId,
            title: req.title,
            message: req.message,
            createdAt: time:utcToString(time:utcNow())
        };
        Notification[] list = notifications[req.customerId] ?: [];
        list.push(n);
        notifications[req.customerId] = list;
        return n;
    }

    resource function get notifications/[string customerId]() returns Notification[] {
        return notifications[customerId] ?: [];
    }

    // ---------- Current account, deposits, contact centre, lending ----------
    resource function get accounts/[string customerId]/transactions() returns AccountTxn[] {
        return accountTxns[customerId] ?: [];
    }

    resource function get deposits/[string customerId]() returns FixedDeposit[] {
        return deposits[customerId] ?: [];
    }

    resource function get crm/[string customerId]/notes() returns ContactNote[] {
        return contactNotes[customerId] ?: [];
    }

    resource function get lending/products() returns LendingProduct[] {
        return lendingProducts;
    }

    resource function post lending/applications(LoanApplicationRequest req) returns LoanApplication {
        LoanApplication app = {
            applicationId: "LA-" + uuid:createType4AsString().substring(0, 6).toUpperAscii(),
            customerId: req.customerId,
            productId: req.productId,
            amount: req.amount,
            tenureMonths: req.tenureMonths,
            purpose: req.purpose,
            notes: req.notes,
            status: "PRE_FILLED",
            createdAt: time:utcToString(time:utcNow())
        };
        LoanApplication[] list = loanApplications[req.customerId] ?: [];
        list.push(app);
        loanApplications[req.customerId] = list;
        log:printInfo(string `Loan application ${app.applicationId} started for ${req.customerId}`);
        return app;
    }

    resource function get lending/applications/[string customerId]() returns LoanApplication[] {
        return loanApplications[customerId] ?: [];
    }

    // The "scanned" settlement letter the demo app pre-fills for Kavin.
    resource function get samples/settlement\-letter() returns string {
        return sampleSettlementLetter;
    }

    // ---------- Demo control ----------
    resource function post admin/reset() returns json {
        customers = seedCustomers();
        cards = seedCards();
        upgradesByKey = {};
        cardTxns = seedCardTxns();
        notifications = {};
        accountTxns = seedAccountTxns();
        deposits = seedDeposits();
        contactNotes = seedContactNotes();
        loanApplications = {};
        promotionNotices = publishSeedPromotions ? seedPromotions() : [];
        dbStale = true;
        log:printInfo("Mock bank data reset");
        return {reset: true};
    }
}
