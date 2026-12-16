// card_upgrade: records passed between workflow steps.
// What reaches an agent is masked: tokens instead of IDs, no names. Real customer IDs stay
// inside the workflow service (needed to open a case and call the bank).

# Starts the promotion insights workflow: marketing introduced this offer.
public type InsightsInput record {|
    string insightsId;
    string promoId;
|};

# A customer the agent shortlisted: card (masked) and the habit code worked out from their raw
# transactions, plus the real ID for the workflow.
public type TargetCustomer record {|
    string customerId;          // never sent to an agent
    CardProfile card;           // masked
    Habit[] habits;
|};

# The targeting agent's answer: the searches it ran and the shortlist (pseudonymous refs).
public type TargetSearch record {
    string criteria;
    int|string found = 0;       // rows or passages returned; the agent sometimes writes a sentence instead of a number
    string? sql = ();           // the SQL the agent wrote and ran (SQL path)
    string? question = ();      // the question the agent asked the Context Engine (Context Engine path)
};

# One decision in the agent's answer (open: the agent may add keys; code builds a GapDecision from it).
public type AgentDecision record {
    string ref;
    string status;
    string? promoId = ();
    string? merchant = ();
    string? requiredCard = ();
    decimal? perVisitSaving = ();
    decimal? monthlySaving = ();
    string? customerMessage = ();   // the agent sends null when there is nothing to tell the customer (NO_MATCH)
    string? reasoning = ();
    string[]? evidence = ();
    decimal? confidence = ();
};

# The card offer agent's whole answer for a new promotion.
public type CampaignAgentAnswer record {
    json promo;
    TargetSearch[] searches = [];
    int? population = ();
    string? reasoning = ();
    AgentDecision[] decisions = [];
};

# What the campaign carries on after code checked the agent's answer.
public type CampaignFindings record {|
    PromotionTerms promo;
    Assessment[] assessments;
|};

# The agent's verdict for one customer, after code checked it.
public type Assessment record {|
    string customerId;
    string customerToken;
    string card;                // e.g. "NOVA GOLD"
    GapDecision decision;
|};

# One card-upgrade case: a customer the agent found a gap (or a fit) for.
public type CardUpgradeInput record {|
    string caseId;
    string campaignId;
    string customerId;
    PromotionTerms promo;
    GapDecision decision;
    string card = "";           // the customer's current card, e.g. "NOVA GOLD" (shown to the Card Centre)
    string customerToken = "";  // the customer's pseudonym
|};

public type CardProfile record {|
    string customerToken;
    string cardToken;
    string network;
    string tier;
    string cardType;
|};

# A regular habit, worked out by code from the customer's raw card transactions.
public type Habit record {|
    string merchant;
    string category;
    string usualDay;
    int visitsLast8Weeks;
    decimal typicalBill;
    decimal lowestBill;
|};

# One promotion's conditions, read by the offer_reader agent from the offer's free text.
public type PromotionTerms record {|
    string promoId;
    string merchant;
    string[] days;
    decimal? minSpend;
    string[] eligibleCards;
    decimal? discountPct;
    decimal? maxDiscountPerBill;
    decimal? flatDiscount;
    string summary;
|};

# An earlier offer to this customer and how it ended (the learning loop). Masked: no IDs.
public type PastOffer record {|
    string offerType;
    string? promoId;
    string? merchant;
    string? requiredCard;
    string outcome;            // PROMOTED | NO_REPLY | NOT_NOW | DECLINED_BY_BANK | APPROVAL_EXPIRED | UPGRADED | UPGRADED_AND_SAVED | UPGRADED_NOT_YET_USED
    string closedAt;
|};

public type SavingEstimate record {|
    decimal perVisit;
    decimal perMonth;
    string basis;
|};

# The card-gap agent's answer (then checked by code).
public type GapDecision record {|
    string status;              // QUALIFIES | GAP | SWITCH | NO_MATCH
    string? promoId;
    string? merchant;
    string? requiredCard;       // a card name from the bank catalog, e.g. "Nova Platinum Credit"
    boolean? upgradeEligible;
    decimal? perVisitSaving;
    decimal? monthlySaving;
    string customerMessage;
    string reasoning;
    string[] evidence;
    decimal confidence;
|};

# One row of the campaign view: what the agent found for a customer and what happened.
public type CampaignRow record {|
    string customerId;
    string card;
    string status;              // QUALIFIES | GAP | SWITCH | NO_MATCH
    string reasoning;
    string action;              // e.g. "Upgrade offer sent", "Reminder sent", "Nothing sent"
    string? caseId;
    string? customerToken = ();     // the customer's pseudonym, shown on the marketing dashboard
    string? requiredCard = ();      // the card the offer needs, when the customer's card doesn't get it
    decimal? monthlySaving = ();    // code-checked saving per month on the right card
    string? habit = ();             // the habit code worked out, in plain words
|};

public type Campaign record {|
    string campaignId;
    string promoId;
    string? offer;              // the offer's one-line summary, once read
    string startedAt;
    string status;              // RUNNING | COMPLETED | FAILED
    string? failure = ();       // why the campaign stopped, when it failed
    CampaignRow[] rows;
    int population = 0;         // cardholders the agent's queries covered
    string[] searches = [];     // what each of the agent's queries found, in plain words
    string? targeting = ();     // the agent's own words on how it chose them
    json rawLog = [];           // every tool call the agent made: tool, server, arguments, raw result (cut), turn and time
    json agentRun = ();         // the run's trace: Agent Manager trace ID, agent trace ID, start, end, duration, turns
    string dataMode = "";       // how the agent reached the data: "combined", "curated" or "context_engine"
|};

public type CardOfferReply record {|
    boolean accept;
|};

# The Card Centre's decision on an upgrade (or new card) the customer asked for.
public type CardApproval record {|
    boolean approve;
    string? note = ();
|};

public type UpgradeResult record {|
    string newTier;
    string upgradedAt;
|};

public type PurchaseCheck record {|
    boolean found;
    string? merchantRaw;
    decimal? amount;
    decimal? saved;
|};
