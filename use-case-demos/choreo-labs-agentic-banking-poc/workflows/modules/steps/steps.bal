// steps: generic workflow activities shared by every workflow.
// Workflows must be deterministic, so anything with a side effect (audit lines,
// notifications, bank calls, LLM calls) runs inside an @workflow:Activity.
// A completed activity's result is stored and reused on replay, so a restart
// never re-sends a notification or re-asks the model.
// Activities return a value (true) so callers can bind it: boolean _ = check ctx->callActivity(...).

import ballerina/workflow;
import insight_workflows.bank;
import insight_workflows.cases;

@workflow:Activity
public function auditStep(string caseId, string actor, string step, string summary) returns boolean|error {
    cases:audit(caseId, actor, step, summary);
    return true;
}

@workflow:Activity
public function closeCase(string caseId, string customerId, string offerType, string outcome, string summary) returns boolean|error {
    cases:audit(caseId, "WORKFLOW", "Case closed", summary);
    cases:updateCase(caseId, "COMPLETED", outcome);
    cases:recordFeedback({caseId, customerId, offerType, outcome});
    return true;
}

# A run that stopped on an error: say why on the case, and mark the case failed so nobody waits on it.
@workflow:Activity
public function failCase(string caseId, string reason) returns boolean|error {
    cases:audit(caseId, "WORKFLOW", "Run stopped", string `The run stopped on an error, so nothing was sent: ${reason}`);
    cases:updateCase(caseId, "FAILED", "FAILED");
    return true;
}

@workflow:Activity
public function isOfferSuppressed(string caseId, string customerId, string offerType) returns boolean|error {
    boolean suppressed = cases:offerSuppressed(customerId, offerType);
    if suppressed {
        cases:audit(caseId, "CODE", "Contact check", string `${offerType} offer was declined recently, so the customer is not contacted again yet.`);
    } else {
        cases:audit(caseId, "CODE", "Contact check", "No recent declines for this offer. OK to continue.");
    }
    return suppressed;
}

@workflow:Activity
public function suppressOffer(string caseId, string customerId, string offerType, int days) returns boolean|error {
    cases:suppressOfferFor(customerId, offerType, days);
    cases:audit(caseId, "CODE", "Respect the customer's choice", string `${offerType} offers paused for ${days} days.`);
    return true;
}

# Sends an app notification. Code adds the customer's first name; the model never sees it.
@workflow:Activity
public function notifyCustomer(string caseId, string customerId, string title, string message) returns boolean|error {
    bank:Customer c = check bank:getCustomer(customerId);
    int? space = c.fullName.indexOf(" ");
    string firstName = space is int ? c.fullName.substring(0, space) : c.fullName;
    _ = check bank:sendNotification(customerId, title, string `Hi ${firstName}, ${message}`);
    cases:audit(caseId, "WORKFLOW", "Notified customer", string `App notification sent: "${title}"`);
    return true;
}
