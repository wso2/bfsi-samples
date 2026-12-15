// agents: the workflow's client for the AI agents in Choreo Agent Manager. The demo uses ONE agent,
// card_offer_agent (the card offer agent); merchant_reader and offer_reader stay available but the demo
// no longer calls them
// (Phase A: local, self-hosted · Phase B: Choreo Agent Platform). See ../../agents/.
// Only masked data is sent: callers mask before calling these functions.

import ballerina/http;
import ballerina/lang.runtime;
import ballerina/log;
import ballerina/random;
import ballerina/time;

configurable string merchantReaderUrl = "http://localhost:8291";
configurable string offerReaderUrl = "http://localhost:8292";
configurable string cardOfferAgentUrl = "http://localhost:8293";
# The path of the agent's campaign endpoint under cardOfferAgentUrl: "/campaign" for card_offer_agent, "" when the URL
# already ends at the endpoint (the Agent Builder agent's POST /promotion-insight).
configurable string cardOfferAgentPath = "/campaign";
# Bearer token for the agent endpoints, if Agent Manager / the Agent Platform requires one. Empty = none.
configurable string agentsBearerToken = "";
# Per-agent API keys issued by Agent Manager for its gateway (sent as x-api-key). Empty = none.
configurable string merchantReaderApiKey = "";
configurable string offerReaderApiKey = "";
configurable string cardOfferAgentApiKey = "";

// A fresh connection per call: agent calls are long and infrequent, and a pooled connection the agent
// has already closed fails the next call ("Remote host closed the connection before initiating inbound response").
final http:Client merchantReader = check new (merchantReaderUrl, timeout = 120, http1Settings = {keepAlive: http:KEEPALIVE_NEVER});
final http:Client offerReader = check new (offerReaderUrl, timeout = 120, http1Settings = {keepAlive: http:KEEPALIVE_NEVER});
// One agent run reads the offer, searches and decides for every customer it found: allow it time.
final http:Client cardOfferAgent = check new (cardOfferAgentUrl, timeout = 300, http1Settings = {keepAlive: http:KEEPALIVE_NEVER});

function authHeaders(string apiKey) returns map<string> {
    map<string> headers = {};
    if agentsBearerToken != "" {
        headers["Authorization"] = "Bearer " + agentsBearerToken;
    }
    if apiKey != "" {
        headers["x-api-key"] = apiKey;
    }
    return headers;
}

# Canonical form of a messy merchant string.
public type MerchantMapping record {|
    string merchantRaw;
    string merchant;
    string category;
    string? city;
|};

# merchant_reader: messy card-statement strings → canonical merchants.
public function normalizeMerchants(string[] raws) returns MerchantMapping[]|error {
    if raws.length() == 0 {
        return [];
    }
    MerchantMapping[] mappings = check merchantReader->post("/merchants", {raws}, authHeaders(merchantReaderApiKey));
    return mappings;
}

# card_offer_agent, the card offer agent (the demo's one agent): gets only the new promotion's ID, reads it,
# plans and runs its own read-only SQL on the bank's data and decides per customer it found. pastOffers is keyed by pseudonymous
# ref (learning loop). Returns {promo, searches, population, reasoning, decisions, agentRun}.
# The call carries a trace ID of its own (W3C traceparent) and the workflow reports it as the run's root span, so each
# run is one trace in Agent Manager, linked from the Insights page.
public function runCampaign(string sessionId, string promoId, json pastOffers, string mode = "combined") returns json|error {
    string traceId = randomHex(16);
    string spanId = randomHex(8);
    time:Utc began = time:utcNow();
    string startedAt = time:utcToString(began);
    map<string> headers = authHeaders(cardOfferAgentApiKey);
    headers["traceparent"] = string `00-${traceId}-${spanId}-01`;
    json|error result = cardOfferAgent->post(cardOfferAgentPath, {sessionId, promoId, pastOffers, mode}, headers);
    time:Utc ended = time:utcNow();
    string outcome = result is error ? result.message()
        : result is map<json> && result["decisions"] is json[] ? string `${(<json[]>result["decisions"]).length()} customer decision(s)` : "answered";
    Usage? usage = result is error ? () : runUsage(traceId, began);
    reportCall(traceId, spanId, began, ended, sessionId, promoId, outcome, result is error, usage);
    if result is map<json> {
        result["agentRun"] = {traceId, traceUrl: traceUrl(traceId), startedAt, endedAt: time:utcToString(ended),
            ms: <int>(time:utcDiffSeconds(ended, began) * 1000d), mode,
            inputTokens: usage?.inputTokens, outputTokens: usage?.outputTokens, modelCalls: usage?.calls, costUsd: usage?.costUsd};
    }
    return result;
}

# Agent Manager's OTLP endpoint and the agent's tracing key: the workflow's call becomes the root span of the run's
# trace, so the run is listed under the agent in Agent Manager (Traces, evaluations). Empty = not reported.
configurable string ampOtelUrl = "";
configurable string ampTraceKey = "";

final http:Client? otel = ampOtelUrl == "" ? () : check new (ampOtelUrl, timeout = 10);

# Reports the workflow's call to the agent as the root span of its trace (best effort: a failure is only logged).
isolated function reportCall(string traceId, string spanId, time:Utc began, time:Utc ended, string sessionId,
        string promoId, string outcome, boolean failed, Usage? usage = ()) {
    http:Client? traceSink = otel;
    if traceSink is () {
        return;
    }
    // Agent Manager shows it as a workflow step: the trace tree classifies spans by name ("execute_task ..."), the span
    // details by traceloop.span.kind, which also brings its input and output.
    json attr = [
        {key: "traceloop.span.kind", value: {stringValue: "workflow"}},
        {key: "traceloop.entity.name", value: {stringValue: "Promotion insights"}},
        {key: "traceloop.entity.input", value: {stringValue: {promoId, campaignId: sessionId}.toJsonString()}},
        {key: "traceloop.entity.output", value: {stringValue: outcome}},
        {key: "promotion.id", value: {stringValue: promoId}},
        {key: "campaign.id", value: {stringValue: sessionId}}
    ];
    // The run's model usage and cost: Agent Manager shows the root span's gen_ai.usage.* as the run's tokens.
    if usage is Usage {
        attr = [...<json[]>attr,
            {key: "gen_ai.usage.input_tokens", value: {intValue: usage.inputTokens.toString()}},
            {key: "gen_ai.usage.output_tokens", value: {intValue: usage.outputTokens.toString()}},
            {key: "gen_ai.usage.cost_usd", value: {doubleValue: <float>usage.costUsd}},
            {key: "gen_ai.usage.model_calls", value: {intValue: usage.calls.toString()}}
        ];
    }
    json span = {
        traceId, spanId, name: "execute_task Promotion insights", kind: 3,
        startTimeUnixNano: nanos(began), endTimeUnixNano: nanos(ended), attributes: attr,
        status: failed ? {code: 2, message: outcome} : {code: 1}
    };
    json body = {resourceSpans: [{'resource: {attributes: [{key: "service.name", value: {stringValue: "insights-workflow"}}]},
        scopeSpans: [{scope: {name: "insight_workflows"}, spans: [span]}]}]};
    http:Response|error r = traceSink->post("", body, {"x-amp-api-key": ampTraceKey});
    if r is error || r.statusCode >= 300 {
        log:printWarn("could not report the agent call to Agent Manager's traces", traceId = traceId);
    }
}

// ---- The run's model usage and cost ----
# Agent Manager's trace API, read with the platform's API client (client credentials, scope trace-read). Each of the
# agent's model calls is a span carrying its tokens; the workflow adds them up once the agent's spans have arrived.
configurable string ampTracesUrl = "";
configurable string ampTokenUrl = "";
configurable string ampClientId = "";
configurable string ampClientSecret = "";
# The model's price in US dollars per million tokens (Claude Haiku 5.5, prompts up to 100K tokens).
configurable decimal inputUsdPerMTok = 0.10;
configurable decimal outputUsdPerMTok = 0.50;

public type Usage record {|
    int inputTokens;
    int outputTokens;
    int calls;
    decimal costUsd;
|};

# The tokens and cost of one run, from its trace (best effort: () when the traces cannot be read in time).
function runUsage(string traceId, time:Utc began) returns Usage? {
    if ampTracesUrl == "" || ampTokenUrl == "" {
        return;
    }
    do {
        http:Client thunder = check new (ampTokenUrl, timeout = 10);
        json tok = check thunder->post("", string `grant_type=client_credentials&scope=amp:observability:trace-read`,
            {"Authorization": "Basic " + (ampClientId + ":" + ampClientSecret).toBytes().toBase64()},
            "application/x-www-form-urlencoded");
        string bearer = check tok.access_token;
        http:Client traces = check new (ampTracesUrl, timeout = 20);
        map<string> auth = {"Authorization": "Bearer " + bearer};
        string q = string `organization=${ampOrganization}&project=${ampProject}&agent=${ampAgent}&environment=${ampEnvironment}`
            + string `&startTime=${time:utcToString(time:utcAddSeconds(began, -120))}&endTime=${time:utcToString(time:utcAddSeconds(time:utcNow(), 600))}`;
        // The agent exports its spans in batches: wait until its model calls stop arriving (up to about a minute).
        string[] llm = [];
        foreach int i in 0 ..< 12 {
            json spans = check traces->get(string `/traces/${traceId}/spans?${q}&limit=1000`, auth);
            json[] all = spans.spans is json[] ? <json[]>(check spans.spans) : [];
            string[] now = from json sp in all where (check sp.spanKind) == "llm" select check sp.spanId;
            if now.length() > 0 && now.length() == llm.length() {
                break;
            }
            llm = now;
            runtime:sleep(5);
        }
        if llm.length() == 0 {
            return;
        }
        int input = 0;
        int output = 0;
        foreach string id in llm {
            json d = check traces->get(string `/traces/${traceId}/spans/${id}?${q}`, auth);
            json|error tu = d.ampAttributes.data.tokenUsage;
            if tu is map<json> {
                input += tu["inputTokens"] is int ? <int>tu["inputTokens"] : 0;
                output += tu["outputTokens"] is int ? <int>tu["outputTokens"] : 0;
            }
        }
        decimal cost = (<decimal>input * inputUsdPerMTok + <decimal>output * outputUsdPerMTok) / 1000000d;
        return {inputTokens: input, outputTokens: output, calls: llm.length(), costUsd: cost.round(6)};
    } on fail error e {
        log:printWarn("could not read the run's model usage from Agent Manager", traceId = traceId, 'error = e);
        return;
    }
}

isolated function nanos(time:Utc t) returns string {
    [int, decimal] [secs, frac] = t;
    return (secs.toString() + (<int>(frac * 1000000000d)).toString().padZero(9));
}

// A run takes minutes, but the connection can drop first: a closed connection, or a gateway in front of the
// agent that gives up early (Choreo Agent Manager's gateway answers 504 after 30 seconds). The agent keeps each
// run's answer by sessionId and keeps working when the caller goes away, so asking again with the same body
// returns the same run's answer (waiting while it is still going), never a second run. Up to about 6 minutes.
function askAgent(string path, json body) returns json|error {
    json|error result = cardOfferAgent->post(path, body, authHeaders(cardOfferAgentApiKey));
    foreach int _ in 1 ... 12 {
        if !isCutShort(result) {
            break;
        }
        result = cardOfferAgent->post(path, body, authHeaders(cardOfferAgentApiKey));
    }
    return result;
}

function isCutShort(json|error result) returns boolean {
    if result is http:ApplicationResponseError {
        int status = result.detail().statusCode;
        return status == 504 || status == 502;
    }
    return result is http:ClientError && result.message().includes("closed the connection");
}

# The Card offer agent (same service as the card offer agent): one bank event or one banker's question in,
# one insight out ({title, kind, department, summary, why, customers, metrics, evidence, suggestedAction, ...}).
# Idempotent per sessionId, so a dropped connection is asked again rather than run twice.
public function runInsight(string sessionId, json event, string? question) returns json|error {
    return askAgent("/insight", {sessionId, event, question});
}

// ---- The run's trace in Agent Manager ----
# Agent Manager's console, and where the agent is registered: each run links to its trace there.
configurable string ampConsoleUrl = "";
configurable string ampOrganization = "default";
configurable string ampProject = "agentic-banking-platform";
configurable string ampAgent = "card-offer-agent";
configurable string ampEnvironment = "default";

isolated function traceUrl(string traceId) returns string? => ampConsoleUrl == "" ? ()
    : string `${ampConsoleUrl}/org/${ampOrganization}/project/${ampProject}/agents/${ampAgent}/environment/${ampEnvironment}/observability/traces?selectedTrace=${traceId}`;

# A random lowercase hex string of `bytes` bytes (trace and span IDs).
isolated function randomHex(int bytes) returns string {
    string out = "";
    foreach int _ in 0 ..< bytes {
        int b = checkpanic random:createIntInRange(0, 256);
        out += (b < 16 ? "0" : "") + int:toHexString(b);
    }
    return out;
}
