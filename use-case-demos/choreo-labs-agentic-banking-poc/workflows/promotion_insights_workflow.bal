// The promotion insights workflow (root module, so Choreo Integrator shows it as a diagram).
// Marketing introduces a card promotion and gives the agent only that. The agent reads it, finds the
// customers it could matter to by planning and running its own queries on the bank's data, and decides
// for each; code checks every answer, and a card-upgrade case opens for every customer it fits.
//
//  trigger    → a new promotion is published (UI: "Publish & find customers")
//  0 wait     → until the offer has reached the Choreo Context Engine: Marketing's system → curation (curated_layers)
//               → marketing_curated → the engine's PostgreSQL connector (durable timer; skipped without an engine)
//  1–3 agent  → ONE agent, card_offer_agent, gets only the promotion's ID. It asks the Context Engine, which
//               connects the department curated layers (Cards: card holdings, spending habits, card catalog;
//               Marketing: promotions; Core banking: customer profiles), reads the offer, finds the customers
//               with the habit, and decides per customer: QUALIFIES / GAP / SWITCH / NO_MATCH (estimatePromoSaving,
//               past outcomes). Its questions are recorded on the campaign timeline. (SQL path: dataAccess = "sql".)
//      code   → checks the offer against the catalog, turns each ref into a customer through the bank,
//               and checks every decision: card rule, minimum bill, network, eligibility, saving recalculated
//  4 cases    → one card-upgrade case per customer the offer fits (card_upgrade_workflow.bal):
//               QUALIFIES → reminder · GAP → upgrade offer · SWITCH → new-card offer; then wait → upgrade/issue
//               → wait for a visit → saving
//
// Scale: the agent never reads raw data. Curation works the transactions into habit records per department, and
// the Context Engine returns only the passages that answer each question.

import ballerina/uuid;
import ballerina/workflow;
import insight_workflows.card_upgrade;
import insight_workflows.cases;

@workflow:Workflow
function promotionInsightsWorkflow(workflow:Context ctx, card_upgrade:InsightsInput input) returns int|error {
    string insightsId = input.insightsId;

    // 0. Wait until the new offer has reached the Context Engine (curation → marketing_curated → the engine),
    //    checking on a durable timer. Without a Context Engine configured this returns at once.
    int attempt = 0;
    while true {
        boolean ready = check ctx->callActivity(card_upgrade:promotionInContext,
            {"campaignId": insightsId, "promoId": input.promoId, "attempt": attempt}, retryPolicy = SAFE_RETRY);
        if ready {
            break;
        }
        attempt += 1;
        if attempt >= card_upgrade:contextCheckLimit() {
            boolean _ = check ctx->callActivity(card_upgrade:contextNotReady, {"campaignId": insightsId, "promoId": input.promoId}, retryPolicy = SAFE_RETRY);
            return 0;
        }
        check ctx.sleep({seconds: <decimal>card_upgrade:contextCheckInterval()});   // durable timer
    }

    // 1–3. ONE agent: it gets only the promotion's ID, reads the offer, searches the customer records
    //      itself and decides per customer it found. Code then checks the offer, every ref and every decision.
    card_upgrade:CampaignFindings|error result = ctx->callActivity(card_upgrade:runInsightsAgent,
        {"campaignId": insightsId, "promoId": input.promoId}, retryPolicy = AGENT_RETRY);
    if result is error {
        boolean _ = check ctx->callActivity(card_upgrade:campaignStopped, {"campaignId": insightsId, "reason": result.message()},
            retryPolicy = SAFE_RETRY);
        return result;
    }
    card_upgrade:CampaignFindings findings = result;
    card_upgrade:PromotionTerms promo = findings.promo;
    card_upgrade:Assessment[] results = findings.assessments;

    // 4. A case for every customer the offer fits. One customer's failure doesn't stop the others: it is
    //    recorded on their row, and the campaign still finishes.
    int opened = 0;
    foreach card_upgrade:Assessment a in results {
        if a.decision.status != "NO_MATCH" {
            string|error started = ctx->callActivity(startCardCase, {"campaignId": insightsId, "assessment": a, "promo": promo},
                retryPolicy = SAFE_RETRY);
            if started is error {
                boolean _ = check ctx->callActivity(card_upgrade:caseNotOpened,
                    {"campaignId": insightsId, "customerId": a.customerId, "customerToken": a.customerToken, "reason": started.message()}, retryPolicy = SAFE_RETRY);
            } else {
                opened += 1;
            }
        }
    }

    boolean _ = check ctx->callActivity(card_upgrade:finishInsights, {"campaignId": insightsId, "casesOpened": opened}, retryPolicy = SAFE_RETRY);
    return opened;
}

# Opens the card-upgrade case for one customer, carrying the agent's checked verdict.
@workflow:Activity
function startCardCase(string campaignId, card_upgrade:Assessment assessment, card_upgrade:PromotionTerms promo) returns string|error {
    // One case per customer per campaign (introducing the offer again starts a new campaign).
    string caseId = string `CU-${campaignId.substring(9)}-${assessment.customerToken}`;
    card_upgrade:GapDecision d = assessment.decision;
    string what = d.status == "GAP" ? string `needs ${d.requiredCard ?: "a higher-tier card"}: upgrade offer`
        : d.status == "SWITCH" ? string `needs a card on another network, ${d.requiredCard ?: "a new card"}: new-card offer`
        : "card already qualifies: reminder";
    cases:audit(caseId, "SYSTEM", "Case opened",
        string `Opened by campaign ${campaignId} for offer ${promo.promoId}. ${assessment.card}, ${what}.`);
    cases:audit(caseId, "AGENT", "Card-gap agent (from the campaign)", string `${d.status}: ${d.reasoning}`, d.toJson());
    card_upgrade:CardUpgradeInput input = {caseId, campaignId, customerId: assessment.customerId, promo, decision: d,
        card: assessment.card, customerToken: assessment.customerToken};
    // The case ID is the workflow's ID, so a retried activity joins the case it already started instead of a second one.
    string|workflow:InstanceAlreadyExistsError|error run = workflow:runWithId(cardUpgradeWorkflow, caseId, input,
        ifRunning = workflow:USE_EXISTING, ifClosed = workflow:REJECT_DUPLICATE);
    if run is error && !(run is workflow:InstanceAlreadyExistsError) {
        return run;
    }
    string workflowId = caseId;
    _ = openCase(caseId, workflowId, "Card upgrade", assessment.customerId);
    card_upgrade:setCampaignAction(campaignId, assessment.customerId,
        d.status == "GAP" ? "Upgrade offer sent" : d.status == "SWITCH" ? "New-card offer sent" : "Reminder sent", caseId);
    cases:audit(campaignId, "WORKFLOW", "4 · Open case", string `${assessment.customerToken}: ${what} → ${caseId}.`);
    return caseId;
}

# Starts a campaign for an offer that marketing just published.
function startCampaign(string promoId) returns cases:CaseInfo|error {
    string campaignId = "INSIGHTS-" + uuid:createType4AsString().substring(0, 6).toUpperAscii();
    card_upgrade:startCampaignRun(campaignId, promoId);
    cases:audit(campaignId, "SYSTEM", "Promotion introduced", string `Offer ${promoId} published. The agent will find who it fits.`);
    card_upgrade:InsightsInput input = {insightsId: campaignId, promoId};
    string workflowId = check workflow:run(promotionInsightsWorkflow, input);
    return openCase(campaignId, workflowId, "Promotion insights", "ALL");
}
