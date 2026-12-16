// card_upgrade: settings read from Config.toml ([choreolabs.insight_workflows.card_upgrade]).
// The workflow lives in the root module (so Choreo Integrator shows it) and reads these through the getters.

configurable int customerReplyWaitSeconds = 180;
# How long the Card Centre has to approve an accepted offer before the request expires.
configurable int officerApprovalWaitSeconds = 86400;
configurable int purchaseCheckIntervalSeconds = 15;
configurable int purchaseCheckAttempts = 12;
# Below this confidence the agent's finding is not acted on.
configurable decimal minAgentConfidence = 0.6;

public isolated function replyWaitSeconds() returns int => customerReplyWaitSeconds;
public isolated function approvalWaitSeconds() returns int => officerApprovalWaitSeconds;
public isolated function purchaseCheckInterval() returns int => purchaseCheckIntervalSeconds;
public isolated function purchaseCheckLimit() returns int => purchaseCheckAttempts;
isolated function minConfidence() returns decimal => minAgentConfidence;

# Waiting for a new promotion to reach the Context Engine (curation → marketing_curated → the engine's connector).
configurable int contextCheckIntervalSeconds = 15;
configurable int contextCheckAttempts = 60;            // 15 minutes at the default interval

public isolated function contextCheckInterval() returns int => contextCheckIntervalSeconds;
public isolated function contextCheckLimit() returns int => contextCheckAttempts;

# How the card offer agent reaches the bank's data for the next campaign, chosen on the Insights page:
# "combined" (the Context Engine for the promotion and policy, the departments' MCP servers for exact lists and
# numbers), "curated" (the departments' curated data only, exact SQL through their MCP servers) or "context_engine"
# (the Choreo Context Engine only). Kept in memory; Config.toml sets the starting value.
configurable string agentDataMode = "combined";
isolated string dataMode = agentDataMode;

public isolated function getDataMode() returns string {
    lock {
        return dataMode;
    }
}

public isolated function setDataMode(string mode) returns string|error {
    if mode != "combined" && mode != "curated" && mode != "context_engine" {
        return error(string `Unknown data mode '${mode}': use "combined", "curated" or "context_engine"`);
    }
    lock {
        dataMode = mode;
    }
    return mode;
}
