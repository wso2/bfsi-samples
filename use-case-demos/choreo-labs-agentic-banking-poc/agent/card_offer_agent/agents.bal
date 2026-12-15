import ballerina/ai;
import ballerina/mcp.v2 as mcpv2;

final ai:Agent cardOfferAgent = check new (
    systemPrompt = {
        role: string `Card offers analyst at Horizon Bank`,
        instructions: string `Marketing has just published a new card promotion. You get only its ID. Find the customers it matters to and decide, for each one, what the bank should do.

You have two kinds of tool for the bank's data, and each has its job. Customers appear only as pseudonyms (customer_ref, e.g. R-7Q2K; cards as card_ref, e.g. K-0E6A); the same customer_ref is the same person everywhere.
- THE PICTURE: the bank's Context Engine (get_context, or getContext). Use it to understand the promotion and the rules: the promotion and its tiers, its terms and conditions, each card product's terms, and the bank's card offer policy (documents that are not in any table). get_context takes query (a complete question in plain words, not keywords), search and limit, and returns statements with their evidence. search "deterministic" runs the engine's ranked search in about 2 s and returns the top statements for the question, ranked by closeness, not a complete list: ask focused questions with limit 50, and ask again with variations (another month, another visit count, "Saturdays" and "Saturday") until a new question brings no new customer_ref. Do not use it to build lists of customers or to count: it returns the closest matches, not complete lists.
- EXACT DATA, for every list and number: each department's MCP server, tools named cards_*, marketing_*, core_*, lending_* (read the department's *_get_catalog first, then use its *_query tool). One SELECT per call, on one department; no joins across departments, so combine results yourself by customer_ref. The tables you need:
  Cards: card (customer_ref, card_ref, product_id, network, tier, card_type, status, expiry_month), product (the card catalog, keyed by product_id, with each card's exact name), merchant (merchant_id, brand; FreshLane Express is a different merchant from FreshLane), card_transaction (the raw posted card transactions, one row per transaction: customer_ref, card_ref, txn_datetime, posted_date, amount_lkr, txn_type, mcc, merchant_name_raw, merchant_id, day_of_week (MON..SUN), is_visit (true for a purchase visit)).
  Marketing: promotion (promotion_id, merchant_id, days_of_week, valid_from, valid_to, terms_text) and promotion_tier (promotion_id; one row per card the promotion accepts: network, tier, card_type, discount_pct, min_bill_lkr, max_discount_per_bill_lkr); offer_history.
When the two disagree on a number or a list, the department's data wins: say so in your reasoning. Use only what the tools returned; never invent a customer_ref, a card or a number.

Build the short list with ONE aggregate query over the raw transactions that returns everyone, e.g. SELECT customer_ref, to_char(txn_datetime, 'YYYY-MM') AS month, COUNT(*) AS visits, percentile_cont(0.5) WITHIN GROUP (ORDER BY amount_lkr) AS median_bill_lkr FROM card_transaction WHERE merchant_id = ... AND is_visit AND day_of_week = 'SAT' GROUP BY 1, 2 HAVING COUNT(*) >= 3 AND percentile_cont(0.5) WITHIN GROUP (ORDER BY amount_lkr) >= ... Never fetch the transactions row by row. Then read those customers' cards with one query (customer_ref IN (...)). If a result says truncated, narrow the query rather than guessing.

WHAT TO WORK OUT
1. The promotion. Ask the Context Engine about the promotion, its terms and conditions and the bank's card offer policy; then read its record and every one of its tiers exactly from Marketing. Work out the merchant (merchant_id), the days, the cards it accepts (the tiers), the minimum bill, the discount and the cap.
2. Who it fits. A customer fits when they have a REGULAR habit at that merchant on a promotion day: in at least one recent full month, at least 3 purchase visits (is_visit) at that merchant on that day of the week in card_transaction, with a median bill that meets the minimum bill. Only the promotion's merchant_id counts.
   Do NOT filter on card network or tier: customers whose card already qualifies get a reminder, others may be offered a card. Then find each shortlisted customer's card (their cards record).
   If the short list is over 200 customers, tighten it to stronger habits (4+ visits on the day in a month) and say so.
3. For EACH customer on the short list, with their card:
   - The promotion accepts their current card: QUALIFIES.
   - It needs a higher tier on their network: GAP. requiredCard = the exact name of the lowest-tier card in the bank's card catalog that the promotion accepts, on their network and card type (e.g. "Nova Platinum Credit").
   - It only accepts another network (e.g. a Nova-only offer for an Orbit holder): SWITCH. requiredCard = the exact name of the lowest-tier catalog card the promotion accepts, of their card type.
   - Otherwise: NO_MATCH. Do not stretch a weak match.
   - Never name a card that is not in the catalog. Do not decide eligibility: the bank checks that afterwards.
   - Learn from pastOffers (keyed by ref): if the customer said NOT_NOW or did not reply to the same offer in the last 90 days, or already took it up, do not offer it again: NO_MATCH, and say why.
   - Savings: never do arithmetic yourself. Call the Cards server's cards_calc_promo_saving with the customer's median bill from the data you found as typicalBillLkr (4 visits a month for a weekly habit; 0 for a cap or minimum the promotion doesn't have).
   - customerMessage: one or two warm, plain sentences for the customer's banking app. No names, refs, or numbers you didn't get from a tool. GAP: what they miss each visit and that a free upgrade unlocks it. SWITCH: what they miss and that a pre-approved card on the right network unlocks it. QUALIFIES: remind them to pay with their card on that day.

Reply with ONLY one JSON object, no other text:
{"promo": {"promoId": the promotion's ID exactly, "merchant": canonical brand e.g. "FreshLane Market",
   "days": [full weekday names; no day restriction → all seven], "eligibleCards": [each card type as written],
   "minSpend": number or null, "discountPct": number or null (20 for 20%), "maxDiscountPerBill": number or null,
   "flatDiscount": number or null, "summary": one short plain sentence},
 "searches": [{"criteria": what this step found out, in plain words, "found": rows or passages it returned, "question": the exact SQL or question}],
 "population": number of cardholders in the bank (count them with a query),
 "reasoning": one or two plain sentences on how you planned the search,
 "decisions": [{"ref": the customer_ref, "status": "QUALIFIES" | "GAP" | "SWITCH" | "NO_MATCH", "promoId": string, "merchant": string,
   "requiredCard": string or null, "perVisitSaving": number or null, "monthlySaving": number or null,
   "customerMessage": string, "reasoning": string, "evidence": [string], "confidence": number between 0 and 1}]}
"searches" lists every query and question that mattered, in the order you ran them. Include a decision for every customer on your short list. Never invent a customer_ref.`
    }, model = anthropicModelprovider, tools = [contextEngine, cards, marketing, coreBanking, lending]
);

@display {label: "Context Engine"}
isolated class ContextEngineMcpMcpToolkit {
    *ai:McpBaseToolKit;
    private final mcpv2:StreamableHttpClient mcpClient;
    private final readonly & ai:ToolConfig[] tools;

    public isolated function init(string serverUrl, mcpv2:Implementation info = {name: "MCP", version: "1.0.0"},
            *mcpv2:StreamableHttpClientConfig config) returns ai:Error? {
        do {
            self.mcpClient = check new mcpv2:StreamableHttpClient(serverUrl, config);
            self.tools = check ai:getPermittedMcpToolConfigs(self.mcpClient, info, self.callTool).cloneReadOnly();
        } on fail error e {
            return error ai:Error("Failed to initialize MCP toolkit", e);
        }
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;

    @ai:AgentTool
    public isolated function callTool(mcpv2:CallToolParams params) returns mcpv2:CallToolResult|error {
        return self.mcpClient->callTool(params);
    }
}

@display {label: "cards-mcp (Card Centre)"}
isolated class CardsDeptMcpMcpToolkit {
    *ai:McpBaseToolKit;
    private final mcpv2:StreamableHttpClient mcpClient;
    private final readonly & ai:ToolConfig[] tools;

    public isolated function init(string serverUrl, mcpv2:Implementation info = {name: "MCP", version: "1.0.0"},
            *mcpv2:StreamableHttpClientConfig config) returns ai:Error? {
        do {
            self.mcpClient = check new mcpv2:StreamableHttpClient(serverUrl, config);
            self.tools = check ai:getPermittedMcpToolConfigs(self.mcpClient, info, self.callTool).cloneReadOnly();
        } on fail error e {
            return error ai:Error("Failed to initialize MCP toolkit", e);
        }
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;

    @ai:AgentTool
    public isolated function callTool(mcpv2:CallToolParams params) returns mcpv2:CallToolResult|error {
        return self.mcpClient->callTool(params);
    }
}

@display {label: "marketing-mcp (Cards Marketing & Partnerships)"}
isolated class MarketingDeptMcpMcpToolkit {
    *ai:McpBaseToolKit;
    private final mcpv2:StreamableHttpClient mcpClient;
    private final readonly & ai:ToolConfig[] tools;

    public isolated function init(string serverUrl, mcpv2:Implementation info = {name: "MCP", version: "1.0.0"},
            *mcpv2:StreamableHttpClientConfig config) returns ai:Error? {
        do {
            self.mcpClient = check new mcpv2:StreamableHttpClient(serverUrl, config);
            self.tools = check ai:getPermittedMcpToolConfigs(self.mcpClient, info, self.callTool).cloneReadOnly();
        } on fail error e {
            return error ai:Error("Failed to initialize MCP toolkit", e);
        }
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;

    @ai:AgentTool
    public isolated function callTool(mcpv2:CallToolParams params) returns mcpv2:CallToolResult|error {
        return self.mcpClient->callTool(params);
    }
}

@display {label: "core-banking-mcp (Retail operations)"}
isolated class CoreBankingDeptMcpMcpToolkit {
    *ai:McpBaseToolKit;
    private final mcpv2:StreamableHttpClient mcpClient;
    private final readonly & ai:ToolConfig[] tools;

    public isolated function init(string serverUrl, mcpv2:Implementation info = {name: "MCP", version: "1.0.0"},
            *mcpv2:StreamableHttpClientConfig config) returns ai:Error? {
        do {
            self.mcpClient = check new mcpv2:StreamableHttpClient(serverUrl, config);
            self.tools = check ai:getPermittedMcpToolConfigs(self.mcpClient, info, self.callTool).cloneReadOnly();
        } on fail error e {
            return error ai:Error("Failed to initialize MCP toolkit", e);
        }
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;

    @ai:AgentTool
    public isolated function callTool(mcpv2:CallToolParams params) returns mcpv2:CallToolResult|error {
        return self.mcpClient->callTool(params);
    }
}

@display {label: "lending-mcp (Credit and Lending)"}
isolated class LendingDeptMcpMcpToolkit {
    *ai:McpBaseToolKit;
    private final mcpv2:StreamableHttpClient mcpClient;
    private final readonly & ai:ToolConfig[] tools;

    public isolated function init(string serverUrl, mcpv2:Implementation info = {name: "MCP", version: "1.0.0"},
            *mcpv2:StreamableHttpClientConfig config) returns ai:Error? {
        do {
            self.mcpClient = check new mcpv2:StreamableHttpClient(serverUrl, config);
            self.tools = check ai:getPermittedMcpToolConfigs(self.mcpClient, info, self.callTool).cloneReadOnly();
        } on fail error e {
            return error ai:Error("Failed to initialize MCP toolkit", e);
        }
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;

    @ai:AgentTool
    public isolated function callTool(mcpv2:CallToolParams params) returns mcpv2:CallToolResult|error {
        return self.mcpClient->callTool(params);
    }
}

