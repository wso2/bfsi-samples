// bank: typed access to the bank's systems, shared by every workflow.
// In the demo these are the mock_bank services; in a bank they would be core
// banking, card management, deposits, CRM and lending behind Choreo Integrator.

import ballerina/http;

configurable string bankUrl = "http://localhost:8081";

# Optional: when the bank APIs sit behind an API gateway that needs an OAuth2 token (client credentials), set
# bankTokenUrl and the client. Empty = call the bank without a token (this POC).
configurable string bankTokenUrl = "";
configurable string bankClientId = "";
configurable string bankClientSecret = "";
configurable string[] bankScopes = [];

final http:Client bank = check initBankClient();

function initBankClient() returns http:Client|error {
    if bankTokenUrl == "" {
        http:Client plain = check new (bankUrl);
        return plain;
    }
    http:OAuth2ClientCredentialsGrantConfig oauth = {
        tokenUrl: bankTokenUrl,
        clientId: bankClientId,
        clientSecret: bankClientSecret,
        scopes: bankScopes
    };
    http:Client secured = check new (bankUrl, auth = oauth);
    return secured;
}

// ---------- Customers ----------
# The customer behind a pseudonymous ref from the agent's queries (workflow only).
public isolated function customerForRef(string ref) returns string|error {
    RefLookup r = check bank->get(string `/refs/${ref}`);
    return r.customerId;
}

# A customer's pseudonym (the workflow keys past outcomes by it for the agent).
public isolated function refForCustomer(string customerId) returns string|error {
    RefLookup r = check bank->get(string `/customers/${customerId}/ref`);
    return r.ref;
}

public isolated function getCustomer(string customerId) returns Customer|error {
    Customer c = check bank->get(string `/customers/${customerId}`);
    return c;
}

// ---------- Cards ----------
public isolated function getCard(string customerId) returns Card|error {
    Card c = check bank->get(string `/cards/${customerId}`);
    return c;
}

public isolated function getCardTxns(string customerId) returns CardTxn[]|error {
    CardTxn[] txns = check bank->get(string `/cards/${customerId}/transactions`);
    return txns;
}

public isolated function addCardTxn(string customerId, NewCardTxn txn) returns CardTxn|error {
    CardTxn created = check bank->post(string `/cards/${customerId}/transactions`, txn);
    return created;
}

public isolated function checkUpgradeEligibility(string customerId, string targetTier, string? targetNetwork = ())
        returns UpgradeEligibility|error {
    string q = targetNetwork is string ? string `&targetNetwork=${targetNetwork}` : "";
    UpgradeEligibility e = check bank->get(string `/cards/${customerId}/upgrade-eligibility?targetTier=${targetTier}${q}`);
    return e;
}

# Upgrades the card's tier, or with a different targetNetwork, issues a new card on that network.
# idempotencyKey: the same key on a retry returns the first result instead of changing the card again.
public isolated function upgradeCard(string customerId, string targetTier, string? targetNetwork = (),
        string? idempotencyKey = ()) returns Card|error {
    Card c = check bank->post(string `/cards/${customerId}/upgrade`, {targetTier, targetNetwork, idempotencyKey});
    return c;
}

// ---------- Promotions ----------
public isolated function getPromotions() returns PromotionsDoc|error {
    PromotionsDoc doc = check bank->get("/promotions/current");
    return doc;
}

# Every offer in the promotions catalog.
public isolated function getPromotionNotices() returns PromotionNotice[]|error {
    PromotionNotice[] list = check bank->get("/promotions/notices");
    return list;
}

# Marketing publishes a new offer.
public isolated function publishPromotion(NewPromotion promo) returns PromotionNotice|error {
    PromotionNotice n = check bank->post("/promotions/notices", promo);
    return n;
}

# The demo's sample new offer.
public isolated function getSamplePromotion() returns NewPromotion|error {
    NewPromotion p = check bank->get("/promotions/sample");
    return p;
}

# One offer from the promotions catalog. Used by code to check the IDs an agent returned.
public isolated function getPromotionNotice(string promoId) returns PromotionNotice|error {
    PromotionNotice n = check bank->get(string `/promotions/notices/${promoId}`);
    return n;
}

// ---------- Notifications (customer app) ----------
public isolated function sendNotification(string customerId, string title, string message) returns Notification|error {
    Notification n = check bank->post("/notifications", {customerId, title, message});
    return n;
}

public isolated function getNotifications(string customerId) returns Notification[]|error {
    Notification[] list = check bank->get(string `/notifications/${customerId}`);
    return list;
}

// ---------- Current account ----------
public isolated function getAccountTxns(string customerId) returns AccountTxn[]|error {
    AccountTxn[] list = check bank->get(string `/accounts/${customerId}/transactions`);
    return list;
}

// ---------- Deposits ----------
public isolated function getDeposits(string customerId) returns FixedDeposit[]|error {
    FixedDeposit[] list = check bank->get(string `/deposits/${customerId}`);
    return list;
}

// ---------- Contact centre ----------
public isolated function getContactNotes(string customerId) returns ContactNote[]|error {
    ContactNote[] list = check bank->get(string `/crm/${customerId}/notes`);
    return list;
}

// ---------- Lending ----------
public isolated function getLendingProducts() returns LendingProduct[]|error {
    LendingProduct[] list = check bank->get("/lending/products");
    return list;
}

public isolated function startLoanApplication(LoanApplicationRequest req) returns LoanApplication|error {
    LoanApplication app = check bank->post("/lending/applications", req);
    return app;
}

public isolated function getSampleSettlementLetter() returns string|error {
    string text = check bank->get("/samples/settlement-letter");
    return text;
}

// ---------- Demo control ----------
public isolated function reset() returns error? {
    json _ = check bank->post("/admin/reset", {});
}
