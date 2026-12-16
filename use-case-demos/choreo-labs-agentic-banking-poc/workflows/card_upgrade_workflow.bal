// The card-upgrade case (root module, so Choreo Integrator shows it as a diagram).
// One case per customer the promotion fits, opened by the promotion insights workflow
// (promotion_insights_workflow.bal) with the agent's verdict already checked by code.
//
//  decision   → "Card already gets the offer?"
//                 Yes → reminder to use the card, done
//                 No  → 1 offer the free upgrade (GAP) or the matching card on the offer's network (SWITCH)
//                         (WAIT for the customer, up to 7 days)
//                       → 2 the Card Centre approves (WAIT for the card officer, on the Card Centre dashboard;
//                            the request expires if nobody decides in time)
//                       → 3 upgrade the card, or issue the new card → 4 WAIT for the next qualifying purchase
//                       → 5 confirm the saving
//  every exit → remember the outcome; the agent sees it in the next campaign for this customer
//
// A workflow function must be deterministic: no clock reads, no HTTP, no LLM calls here.
// Everything with a side effect is an activity (modules/card_upgrade and the shared steps module).

import ballerina/workflow;
import insight_workflows.card_upgrade;
import insight_workflows.steps;
import insight_workflows.util;

const CARD_OFFER_TYPE = "CARD_UPGRADE";

@workflow:Workflow
function cardUpgradeWorkflow(workflow:Context ctx, card_upgrade:CardUpgradeInput input) returns string|error {
    string caseId = input.caseId;
    string customerId = input.customerId;

    card_upgrade:GapDecision decision = input.decision;
    card_upgrade:PromotionTerms promo = input.promo;

    // Decision: card already gets the offer?
    if decision.status == "QUALIFIES" {
        // Yes → promote the offer: a reminder only, no approval, no wait.
        boolean _ = check ctx->callActivity(steps:notifyCustomer, {"caseId": caseId, "customerId": customerId,
            "title": "An offer that fits your week", "message": decision.customerMessage}, retryPolicy = SAFE_RETRY);
        boolean _ = check ctx->callActivity(card_upgrade:closeCardCase, {"caseId": caseId, "customerId": customerId, "decision": decision,
            "outcome": "PROMOTED", "summary": "Card already gets the offer. Customer reminded to use it."}, retryPolicy = SAFE_RETRY);
        return "PROMOTED";
    }

    // No → 1. Offer the upgrade (or, for SWITCH, the matching card) and wait durably for the customer's answer.
    string requiredCard = decision.requiredCard ?: "Nova Platinum Credit";
    boolean switching = decision.status == "SWITCH";
    boolean _ = check ctx->callActivity(steps:notifyCustomer, {"caseId": caseId, "customerId": customerId,
        "title": switching ? string `Get this month's offer with a ${requiredCard} card` : string `Unlock this month's offer with a free ${requiredCard} upgrade`,
        "message": decision.customerMessage}, retryPolicy = SAFE_RETRY);
    boolean _ = check ctx->callActivity(steps:auditStep, {"caseId": caseId, "actor": "WORKFLOW", "step": "Waiting for the customer",
        "summary": string `${switching ? "New-card" : "Upgrade"} offer is in the customer's app. Waiting up to ${card_upgrade:replyWaitSeconds()}s (stands in for 7 days). This wait survives restarts.`}, retryPolicy = SAFE_RETRY);

    // Typed human task: the reply must match card_upgrade:CardOfferReply. Only a timeout means "no reply"
    // (workflow:HumanTaskTimeoutError); any other failure fails the case instead of being hidden as one.
    card_upgrade:CardOfferReply? reply = ();
    do {
        card_upgrade:CardOfferReply answer = check ctx->awaitHumanTask("cardUpgradeOffer",
            {
                caseId: caseId,
                customerId: customerId,
                kind: CARD_OFFER_TYPE,
                offerKind: decision.status,
                message: decision.customerMessage,
                requiredCard: requiredCard,
                perVisitSaving: decision.perVisitSaving,
                monthlySaving: decision.monthlySaving
            },
            userRoles = "CUSTOMER",
            title = switching ? string `Get this month's offer with a ${requiredCard} card`
                : string `Unlock this month's offer with a free ${requiredCard} upgrade`,
            description = decision.customerMessage,
            timeout = {seconds: <decimal>card_upgrade:replyWaitSeconds()});
        reply = answer;
    } on fail error e {
        if !(e is workflow:HumanTaskTimeoutError) {
            return e;
        }
        reply = ();
    }

    if reply is () {
        boolean _ = check ctx->callActivity(card_upgrade:closeCardCase, {"caseId": caseId, "customerId": customerId, "decision": decision,
            "outcome": "NO_REPLY", "summary": "No reply before the offer expired. Nothing changed."}, retryPolicy = SAFE_RETRY);
        return "NO_REPLY";
    }

    boolean _ = check ctx->callActivity(steps:auditStep, {"caseId": caseId, "actor": "HUMAN", "step": "Customer decided",
        "summary": reply.accept ? (switching ? string `Customer tapped Get my ${requiredCard}.` : "Customer tapped Upgrade.")
            : "Customer tapped Not now."}, retryPolicy = SAFE_RETRY);

    if !reply.accept {
        boolean _ = check ctx->callActivity(card_upgrade:closeCardCase, {"caseId": caseId, "customerId": customerId, "decision": decision,
            "outcome": "NOT_NOW", "summary": "Customer said not now. Nothing changed."}, retryPolicy = SAFE_RETRY);
        return "NOT_NOW";
    }

    // 2. The Card Centre approves the upgrade (or the new card) before anything changes. The officer sees the
    //    agent's reasoning and the code checks on their dashboard and decides; the wait survives restarts.
    boolean _ = check ctx->callActivity(steps:notifyCustomer, {"caseId": caseId, "customerId": customerId,
        "title": "We're on it",
        "message": switching ? string `your ${requiredCard} is waiting for a card officer's approval. We'll let you know as soon as it's ready.`
            : string `your free ${requiredCard} upgrade is waiting for a card officer's approval. We'll let you know as soon as it's done.`},
        retryPolicy = SAFE_RETRY);
    boolean _ = check ctx->callActivity(steps:auditStep, {"caseId": caseId, "actor": "WORKFLOW", "step": "Waiting for the Card Centre",
        "summary": string `${switching ? "New-card" : "Upgrade"} request is in the Card Centre's approval queue.`}, retryPolicy = SAFE_RETRY);
    card_upgrade:CardApproval|workflow:HumanTaskError decided = ctx->awaitHumanTask("cardUpgradeApproval",
        {
            caseId: caseId,
            campaignId: input.campaignId,
            customerId: customerId,
            customerToken: input.customerToken,
            kind: "CARD_UPGRADE_APPROVAL",
            offerKind: decision.status,
            currentCard: input.card,
            requiredCard: requiredCard,
            upgradeEligible: decision.upgradeEligible,
            perVisitSaving: decision.perVisitSaving,
            monthlySaving: decision.monthlySaving,
            offer: promo.summary,
            merchant: promo.merchant,
            reasoning: decision.reasoning,
            evidence: decision.evidence,
            confidence: decision.confidence
        },
        userRoles = "CARD_OFFICER",
        title = switching ? string `Approve a new ${requiredCard} card` : string `Approve an upgrade to ${requiredCard}`,
        description = decision.reasoning,
        timeout = {seconds: <decimal>card_upgrade:approvalWaitSeconds()});
    if decided is workflow:HumanTaskTimeoutError {
        // Nobody decided in time: the request expires, the customer is told, and nothing changes.
        boolean _ = check ctx->callActivity(steps:notifyCustomer, {"caseId": caseId, "customerId": customerId,
            "title": "About your card request",
            "message": string `we couldn't complete your ${requiredCard} request in time. Your current card stays as it is; you'll get the offer again next time it fits.`},
            retryPolicy = SAFE_RETRY);
        boolean _ = check ctx->callActivity(card_upgrade:closeCardCase, {"caseId": caseId, "customerId": customerId, "decision": decision,
            "outcome": "APPROVAL_EXPIRED", "summary": "The Card Centre didn't decide in time. The request expired; nothing changed."}, retryPolicy = SAFE_RETRY);
        return "APPROVAL_EXPIRED";
    }
    card_upgrade:CardApproval approval = check decided;
    boolean _ = check ctx->callActivity(steps:auditStep, {"caseId": caseId, "actor": "STAFF",
        "step": approval.approve ? "Card Centre approved" : "Card Centre declined",
        "summary": (approval.approve ? "Approved by the card officer." : "Declined by the card officer.")
            + (approval.note is string ? string ` Note: ${approval.note ?: ""}` : "")}, retryPolicy = SAFE_RETRY);

    if !approval.approve {
        boolean _ = check ctx->callActivity(steps:notifyCustomer, {"caseId": caseId, "customerId": customerId,
            "title": "About your card request",
            "message": string `we can't offer the ${requiredCard} right now. Your current card stays as it is.`}, retryPolicy = SAFE_RETRY);
        boolean _ = check ctx->callActivity(card_upgrade:closeCardCase, {"caseId": caseId, "customerId": customerId, "decision": decision,
            "outcome": "DECLINED_BY_BANK", "summary": "The Card Centre declined the request. Nothing changed."}, retryPolicy = SAFE_RETRY);
        return "DECLINED_BY_BANK";
    }

    // 3. Upgrade the card, or issue the new card on the offer's network
    card_upgrade:UpgradeResult upgraded = check ctx->callActivity(card_upgrade:upgradeCard,
        {"caseId": caseId, "customerId": customerId, "requiredCard": requiredCard, "switching": switching}, retryPolicy = UPGRADE_RETRY);
    boolean _ = check ctx->callActivity(steps:notifyCustomer, {"caseId": caseId, "customerId": customerId,
        "title": switching ? string `Your ${requiredCard} is ready` : "Your card is upgraded",
        "message": switching
            ? string `your new ${requiredCard} is active in the app now, and the card itself arrives in 3–5 working days. This month's offer applies from your next visit.`
            : string `your card is now ${upgraded.newTier}. This month's offer applies from your next visit.`}, retryPolicy = SAFE_RETRY);

    // 4. Wait durably for the next qualifying purchase
    boolean _ = check ctx->callActivity(steps:auditStep, {"caseId": caseId, "actor": "WORKFLOW", "step": "Watching for the next purchase",
        "summary": string `Checking every ${card_upgrade:purchaseCheckInterval()}s (stands in for daily) for a qualifying purchase.`}, retryPolicy = SAFE_RETRY);

    int attempt = 0;
    while attempt < card_upgrade:purchaseCheckLimit() {
        check ctx.sleep({seconds: <decimal>card_upgrade:purchaseCheckInterval()});   // durable timer
        card_upgrade:PurchaseCheck pc = check ctx->callActivity(card_upgrade:checkQualifyingPurchase,
            {"caseId": caseId, "customerId": customerId, "promo": promo, "sinceIso": upgraded.upgradedAt}, retryPolicy = SAFE_RETRY);
        if pc.found {
            // 5. Confirm the saving
            boolean _ = check ctx->callActivity(steps:notifyCustomer, {"caseId": caseId, "customerId": customerId,
                "title": "You saved with your new card",
                "message": string `you saved ${util:lkr(pc.saved ?: 0d)} on your ${promo.merchant} bill today.`}, retryPolicy = SAFE_RETRY);
            boolean _ = check ctx->callActivity(card_upgrade:closeCardCase, {"caseId": caseId, "customerId": customerId, "decision": decision,
                "outcome": "UPGRADED_AND_SAVED", "summary": string `Upgrade used. Customer saved ${util:lkr(pc.saved ?: 0d)} on the first visit.`}, retryPolicy = SAFE_RETRY);
            return "UPGRADED_AND_SAVED";
        }
        attempt += 1;
    }

    boolean _ = check ctx->callActivity(card_upgrade:closeCardCase, {"caseId": caseId, "customerId": customerId, "decision": decision,
        "outcome": "UPGRADED_NOT_YET_USED", "summary": "Card upgraded; no qualifying purchase in the watch window."}, retryPolicy = SAFE_RETRY);
    return "UPGRADED_NOT_YET_USED";
}
