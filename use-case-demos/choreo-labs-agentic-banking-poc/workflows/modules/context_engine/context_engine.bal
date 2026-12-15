// context_engine: the workflow's view of the Choreo Context Engine and the curated layers behind it.
// Before the card offer agent runs, the campaign waits until the new promotion has travelled
//   Marketing's system → curation (curated_layers) → marketing_curated → the engine's connector → indexed,
// so the agent finds it when it asks. Empty contextEngineUrl = no Context Engine (the agent's SQL path): no wait.

import ballerina/http;
import ballerina/log;

configurable string contextEngineUrl = "";
configurable string contextEngineApiKey = "";      // Choreo Cloud: an API key from the engine's API tab (sent as X-API-Key)
configurable string contextEngineToken = "";       // local engine: a bearer token from its static-tokens.json
# The curation integration (curated_layers). Asked to run at once when a promotion is published. Empty = don't ask.
configurable string curationUrl = "http://localhost:8095";

final http:Client engine = check new (contextEngineUrl == "" ? "http://localhost:1" : contextEngineUrl, timeout = 30);
final http:Client curation = check new (curationUrl == "" ? "http://localhost:1" : curationUrl, timeout = 60);

type Evidence record {
    string passage = "";
};

type Fact record {
    string subject = "";
    string 'object = "";
};

# The engine's /v1/context response: the facts it found, the evidence they stand on, and passages in rank order.
type ContextResponse record {
    Fact[]? facts = ();
    Evidence[] evidence = [];
    string[]? passages = ();
};

# Whether the campaign should wait for the Context Engine at all.
public isolated function enabled() returns boolean => contextEngineUrl != "";

# Asks the curation integration to curate now (best effort: the scheduled run catches up anyway).
public isolated function curateNow() {
    if curationUrl == "" {
        return;
    }
    json|error r = curation->post("/curate", {});
    if r is error {
        log:printWarn("Could not ask curated_layers to curate now; its next scheduled run will pick the change up", reason = r.message());
    }
}

# Asks the curation integration to undo what the demo wrote: the offer history cleared, a fresh curation run
# (after the bank's sources were reset), and removed promotions deleted from the Context Engine.
public isolated function resetDemoData() returns json {
    if curationUrl == "" {
        return {skipped: "no curation integration configured"};
    }
    json|error r = curation->post("/demo-reset", {});
    if r is error {
        log:printWarn("Could not reset the curated layer", reason = r.message());
        return {'error: r.message()};
    }
    return r;
}

# Whether the engine already returns a passage about this promotion.
public isolated function promotionIndexed(string promoId) returns boolean|error {
    if !enabled() {
        return true;
    }
    map<string> headers = engineHeaders();
    ContextResponse res = check engine->post("/v1/context",
            {"question": string `What does promotion ${promoId} offer?`, "search": "deterministic", "limit": 5}, headers);
    foreach Fact f in res.facts ?: [] {
        if f.subject.includes(promoId) || f.'object.includes(promoId) {
            return true;
        }
    }
    foreach Evidence e in res.evidence {
        if e.passage.includes(promoId) {
            return true;
        }
    }
    foreach string p in res.passages ?: [] {
        if p.includes(promoId) {
            return true;
        }
    }
    return false;
}

# The engine's credentials: an API key through the Choreo Cloud gateway, or a bearer token on a local engine.
isolated function engineHeaders() returns map<string> {
    map<string> headers = {};
    if contextEngineApiKey != "" {
        headers["X-API-Key"] = contextEngineApiKey;
    }
    if contextEngineToken != "" {
        headers["Authorization"] = "Bearer " + contextEngineToken;
    }
    return headers;
}
