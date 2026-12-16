// The bank's data platform, as the card agent sees it: a read-only SQL view of the bank's ecosystem.
//
// The agent gets a catalog (GET /data/catalog: what data the bank has and how it looks) and runs its own
// SELECT queries (POST /data/query). It plans the queries itself; the database does the heavy work, so the
// agent only ever sees the rows it asked for, never the whole data set.
//
// Demo: an in-memory H2 database, loaded from the mock bank's systems. Production: the bank's data
// warehouse / lake (or a knowledge graph), exposed through the same two calls.
//
// What keeps it safe:
//   - masked tables only: customers appear as a pseudonym (customer_ref); no names, NICs, phone numbers,
//     card numbers, payee names or free-text notes are loaded at all
//   - the query runs as a database user that can only SELECT
//   - one SELECT statement per call, checked in code; results capped at maxQueryRows
//   - every query is logged

import ballerina/log;
import ballerina/sql;
import ballerinax/h2.driver as _;
import ballerinax/java.jdbc;

configurable int maxQueryRows = 200;
# The read-only database user the agent's queries run as (an in-memory H2 database, created at start).
configurable string agentDbPassword = "agent-ro-change-me";

const DB_URL = "jdbc:h2:mem:bankdata;DB_CLOSE_DELAY=-1;DATABASE_TO_LOWER=TRUE";

final jdbc:Client adminDb = check new (DB_URL, "sa", "");
final jdbc:Client agentDb = check initAgentDb();

// Set when a bank system changes (new purchase, card upgrade, new promotion, reset): the next query reloads.
boolean dbStale = true;

function initAgentDb() returns jdbc:Client|error {
    _ = check adminDb->execute(`CREATE TABLE customers (customer_ref VARCHAR(16) PRIMARY KEY, city VARCHAR(64), tenure_years INT)`);
    _ = check adminDb->execute(`CREATE TABLE cards (customer_ref VARCHAR(16), network VARCHAR(16), tier VARCHAR(16),
        card_type VARCHAR(16), credit_limit DECIMAL(14,2), missed_payments_12m INT)`);
    _ = check adminDb->execute(`CREATE TABLE card_transactions (customer_ref VARCHAR(16), posted_on VARCHAR(10),
        weekday VARCHAR(10), merchant_raw VARCHAR(128), amount DECIMAL(14,2))`);
    _ = check adminDb->execute(`CREATE TABLE account_transactions (customer_ref VARCHAR(16), posted_on VARCHAR(10),
        direction VARCHAR(8), channel VARCHAR(24), amount DECIMAL(14,2), status VARCHAR(12))`);
    _ = check adminDb->execute(`CREATE TABLE fixed_deposits (customer_ref VARCHAR(16), principal DECIMAL(14,2),
        rate_pct DECIMAL(6,2), matures_on VARCHAR(10), on_maturity VARCHAR(32))`);
    _ = check adminDb->execute(`CREATE TABLE card_products (product_id VARCHAR(24) PRIMARY KEY, name VARCHAR(64),
        network VARCHAR(16), tier VARCHAR(16), card_type VARCHAR(16), annual_fee DECIMAL(14,2), summary VARCHAR(255))`);
    _ = check adminDb->execute(`CREATE TABLE promotions (promo_id VARCHAR(32) PRIMARY KEY, month_label VARCHAR(32),
        merchant VARCHAR(64), offer_text VARCHAR(1024))`);
    // The agent's database user: SELECT only.
    // The password goes in as a string literal (CREATE USER takes no parameters); single quotes are escaped.
    string pw = re `'`.replaceAll(agentDbPassword, "''");
    sql:ParameterizedQuery createUser = ``;
    createUser.strings = [string `CREATE USER agent_ro PASSWORD '${pw}'`].cloneReadOnly();
    _ = check adminDb->execute(createUser);
    _ = check adminDb->execute(`GRANT SELECT ON SCHEMA public TO agent_ro`);
    jdbc:Client ro = check new (DB_URL, "agent_ro", agentDbPassword);
    return ro;
}

# Reloads the masked tables from the bank's systems (only when something changed).
function syncDb() returns error? {
    if !dbStale {
        return;
    }
    foreach string t in ["customers", "cards", "card_transactions", "account_transactions", "fixed_deposits",
        "card_products", "promotions"] {
        sql:ParameterizedQuery del = ``;
        del.strings = ["DELETE FROM " + t];
        _ = check adminDb->execute(del);
    }
    foreach [string, Customer] [id, c] in customers.entries() {
        string ref = customerRefs[id] ?: id;
        _ = check adminDb->execute(`INSERT INTO customers VALUES (${ref}, ${c.city}, ${c.tenureYears})`);
    }
    foreach [string, Card] [id, c] in cards.entries() {
        string ref = customerRefs[id] ?: id;
        _ = check adminDb->execute(`INSERT INTO cards VALUES (${ref}, ${c.network}, ${c.tier}, ${c.cardType},
            ${c.creditLimit}, ${c.missedPayments12m})`);
    }
    foreach [string, CardTxn[]] [id, list] in cardTxns.entries() {
        string ref = customerRefs[id] ?: id;
        foreach CardTxn t in list {
            string day = t.postedAt.substring(0, 10);
            _ = check adminDb->execute(`INSERT INTO card_transactions VALUES (${ref}, ${day}, ${t.weekday},
                ${t.merchantRaw}, ${t.amount})`);
        }
    }
    // Payee names and narrations stay out: they can name people.
    foreach [string, AccountTxn[]] [id, list] in accountTxns.entries() {
        string ref = customerRefs[id] ?: id;
        foreach AccountTxn t in list {
            _ = check adminDb->execute(`INSERT INTO account_transactions VALUES (${ref}, ${t.postedAt}, ${t.direction},
                ${t.channel}, ${t.amount}, ${t.status})`);
        }
    }
    foreach [string, FixedDeposit[]] [id, list] in deposits.entries() {
        string ref = customerRefs[id] ?: id;
        foreach FixedDeposit d in list {
            _ = check adminDb->execute(`INSERT INTO fixed_deposits VALUES (${ref}, ${d.principal}, ${d.ratePct},
                ${d.maturesOn}, ${d.onMaturity})`);
        }
    }
    foreach CardProduct p in cardProducts {
        _ = check adminDb->execute(`INSERT INTO card_products VALUES (${p.productId}, ${p.name}, ${p.network}, ${p.tier},
            ${p.cardType}, ${p.annualFee}, ${p.summary})`);
    }
    foreach PromotionNotice n in promotionNotices {
        _ = check adminDb->execute(`INSERT INTO promotions VALUES (${n.promoId}, ${n.month}, ${n.merchant}, ${n.text})`);
    }
    dbStale = false;
    log:printInfo("Data platform reloaded from the bank's systems (masked tables)");
}

# Words that never belong in a read-only query (also blocks H2's file and link functions).
final string[] & readonly FORBIDDEN_SQL = ["insert", "update", "delete", "merge", "drop", "alter", "create", "truncate",
    "grant", "revoke", "call", "runscript", "script", "file_read", "file_write", "csvread", "csvwrite", "link_schema",
    "information_schema", "set", "shutdown", "backup"];

# The words in a statement (letters, digits and underscores), lower-cased.
function sqlWords(string s) returns string[] {
    string[] words = [];
    string current = "";
    foreach string ch in s.toLowerAscii() {
        boolean wordChar = (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "_";
        if wordChar {
            current += ch;
        } else if current.length() > 0 {
            words.push(current);
            current = "";
        }
    }
    if current.length() > 0 {
        words.push(current);
    }
    return words;
}

# Why a statement is refused, or () when it may run: one SELECT, nothing else.
function refuseReason(string sqlText) returns string? {
    string s = sqlText.trim().toLowerAscii();
    if s.endsWith(";") {
        s = s.substring(0, s.length() - 1).trim();
    }
    if !(s.startsWith("select") || s.startsWith("with")) {
        return "Only SELECT statements are allowed.";
    }
    if s.includes(";") {
        return "One statement per call.";
    }
    string[] words = sqlWords(s);
    foreach string word in FORBIDDEN_SQL {
        if words.indexOf(word) is int {
            return string `Not allowed in a read-only query: ${word}.`;
        }
    }
    return ();
}

# Runs one read-only query for the agent. Errors come back as text so the agent can fix its SQL.
function runAgentQuery(string sqlText) returns QueryResult {
    string? refused = refuseReason(sqlText);
    if refused is string {
        log:printWarn("Agent query refused", sql = sqlText, reason = refused);
        return {rows: [], rowCount: 0, truncated: false, 'error: refused};
    }
    error? synced = syncDb();
    if synced is error {
        return {rows: [], rowCount: 0, truncated: false, 'error: "Data platform not ready: " + synced.message()};
    }
    string statement = sqlText.trim();
    if statement.endsWith(";") {
        statement = statement.substring(0, statement.length() - 1);
    }
    sql:ParameterizedQuery q = ``;
    q.strings = [statement];
    json[] rows = [];
    boolean truncated = false;
    stream<record {}, sql:Error?> result = agentDb->query(q);
    error? failed = from record {} row in result
        do {
            if rows.length() < maxQueryRows {
                rows.push(row.toJson());
            } else {
                truncated = true;
            }
        };
    if failed is error {
        log:printWarn("Agent query failed", sql = statement, reason = failed.message());
        return {rows: [], rowCount: 0, truncated: false, 'error: failed.message()};
    }
    log:printInfo("Agent query", sql = statement, rows = rows.length(), truncated = truncated);
    return {rows, rowCount: rows.length(), truncated};
}

# What the agent is told about the bank's data before it writes a query.
final string & readonly DATA_CATALOG = string `THE BANK'S DATA (read-only, H2 SQL dialect)

Customers appear only as a pseudonym, customer_ref (e.g. R-7Q2K). There are no names, ID numbers, phone
numbers or card numbers anywhere. All amounts are in LKR. Dates are text, YYYY-MM-DD.

customers(customer_ref, city, tenure_years)
    One row per customer. tenure_years = years with the bank.

cards(customer_ref, network, tier, card_type, credit_limit, missed_payments_12m)
    One credit card per customer. network: NOVA | ORBIT. tier, low to high: CLASSIC, GOLD, PLATINUM, INFINITE.
    card_type: CREDIT | DEBIT.

card_transactions(customer_ref, posted_on, weekday, merchant_raw, amount)
    Every card purchase, about the last 8 weeks. weekday: Monday … Sunday.
    merchant_raw is the statement string exactly as the card network sent it. It is messy: one shop shows up
    in several spellings ("FRESHLANE MARKET - NUGEGODA", "FLM*FRESHLANE NUGE", "POS 4421 FRESHLANE MKT NUGEGODA 03"),
    and one brand can have different outlet types (e.g. "FRESHLANE EXPRESS" is not "FreshLane Market").
    Look at the distinct strings before deciding which ones are the merchant you want.

account_transactions(customer_ref, posted_on, direction, channel, amount, status)
    Current-account movements. direction: DEBIT | CREDIT. channel: SALARY | STANDING_ORDER | CEFT |
    CASH_WITHDRAWAL | LANKAQR. status: POSTED | RETURNED. Payee names and notes are not available.

fixed_deposits(customer_ref, principal, rate_pct, matures_on, on_maturity)
    Fixed deposits held.

card_products(product_id, name, network, tier, card_type, annual_fee, summary)
    The bank's card catalog. Use the exact name when you recommend a card.

promotions(promo_id, month_label, merchant, offer_text)
    Card promotions as marketing published them. offer_text is free text: read it, including the fine print.

RULES
- One SELECT statement per call (WITH … SELECT is fine). Nothing else will run.
- At most ${maxQueryRows} rows come back; "truncated": true means there were more. Aggregate (GROUP BY, COUNT, AVG)
  instead of pulling raw rows, and add filters until the result is small.
- If a query fails, "error" holds the database's message: fix the SQL and try again.
- Text comparison is case-sensitive: use UPPER(merchant_raw) LIKE '%FRESHLANE%'.`;
