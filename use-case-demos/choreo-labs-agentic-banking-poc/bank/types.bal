// Records exposed by the mock bank APIs.
// workflows/modules/bank/types.bal mirrors these shapes.

// ---------- Customers ----------
public type Customer record {|
    string customerId;
    string fullName;
    string nic;          // new 12-digit NIC
    string mobile;
    string city;
    int tenureYears;
|};

// ---------- Cards ----------
public type Card record {|
    string cardId;
    string customerId;
    string nameOnCard;   // stored differently from the core record on purpose
    string maskedPan;
    string network;      // NOVA | ORBIT
    string tier;         // CLASSIC | GOLD | PLATINUM | INFINITE
    string cardType;     // CREDIT | DEBIT
    decimal creditLimit;
    int missedPayments12m;
|};

public type CardTxn record {|
    string txnId;
    string cardId;
    string postedAt;     // ISO-8601
    string weekday;      // Monday ... Sunday
    string merchantRaw;  // exactly as it appears on the statement (messy on purpose)
    decimal amount;
    string currency;
|};

public type NewCardTxn record {|
    string postedAt;
    string weekday;
    string merchantRaw;
    decimal amount;
|};

public type UpgradeEligibility record {|
    string customerId;
    string targetTier;
    boolean eligible;
    string reason;
|};

public type UpgradeRequest record {|
    string targetTier;
    # Set to switch networks (e.g. a Orbit holder gets a Nova): a new card replaces the old one.
    string? targetNetwork = ();
    # The same key on a retry returns the card from the first request, so a lost response never upgrades twice.
    string? idempotencyKey = ();
|};

// ---------- Promotions ----------
public type PromotionsDoc record {|
    string month;
    string text;         // free text, as marketing publishes it
|};

// One offer in the promotions catalog. The text stays free text, as marketing writes it:
// the agent reads it. keywords are what the catalog search matches on (brand, category).
public type PromotionNotice record {|
    string promoId;
    string month;
    string merchant;
    string[] keywords;
    string text;
|};

// ---------- The data platform, for the card agent (see db.bal) ----------
public type QueryRequest record {|
    string sql;
|};

# The rows a query returned (capped), or why it didn't run.
public type QueryResult record {|
    json[] rows;
    int rowCount;
    boolean truncated;
    string 'error?;
|};

# Pseudonym ↔ customer, for the workflow only.
public type RefLookup record {|
    string ref;
    string customerId;
|};

# A new offer published by marketing (POST /promotions/notices). promoId is generated if empty.
public type NewPromotion record {|
    string promoId = "";
    string month;
    string merchant;
    string[] keywords;
    string text;
|};

// ---------- Card products (catalog) ----------
public type CardProduct record {|
    string productId;
    string name;         // e.g. "Nova Platinum Credit"
    string network;      // NOVA | ORBIT
    string tier;         // CLASSIC | GOLD | PLATINUM | INFINITE
    string cardType;     // CREDIT | DEBIT
    decimal annualFee;
    string summary;
|};

// ---------- Notifications (customer app) ----------
public type Notification record {|
    string id;
    string customerId;
    string title;
    string message;
    string createdAt;
|};

public type NewNotification record {|
    string customerId;
    string title;
    string message;
|};

// ---------- Current account ----------
public type AccountTxn record {|
    string txnId;
    string accountId;
    string postedAt;      // YYYY-MM-DD
    string direction;     // DEBIT | CREDIT
    string channel;       // SALARY | STANDING_ORDER | CEFT | CASH_WITHDRAWAL | LANKAQR
    string counterparty;  // as the core system stores it (may be a person)
    string narration;     // free text, messy on purpose
    decimal amount;
    string status;        // POSTED | RETURNED
|};

// ---------- Deposits ----------
public type FixedDeposit record {|
    string depositId;
    string holderName;    // e.g. "S. KAVIN": different from the core record on purpose
    string holderNic;     // old 10-character NIC on purpose
    decimal principal;
    decimal ratePct;
    string maturesOn;
    string onMaturity;
|};

// ---------- Contact centre ----------
public type ContactNote record {|
    string noteId;
    string customerId;
    string createdAt;
    string channel;       // CALL_CENTRE | BRANCH | APP_CHAT
    string agentId;
    string text;          // free text typed by the agent, contains personal data
|};

// ---------- Lending ----------
public type LendingProduct record {|
    string productId;
    string name;
    string brochureText;  // free text
|};

public type LoanApplicationRequest record {|
    string customerId;
    string productId;
    decimal amount;
    int tenureMonths;
    string purpose;
    string notes;
|};

public type LoanApplication record {|
    string applicationId;
    string customerId;
    string productId;
    decimal amount;
    int tenureMonths;
    string purpose;
    string notes;
    string status;
    string createdAt;
|};
