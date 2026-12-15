// Insight runs: every investigation the Card offer agent does, from a bank event or a banker's question.
//
//   bankEvents()      the events the curated layer's data API detects now (data/pipeline/data_api.py),
//                     each marked with the insight already made from it, if any
//   newRun / listRuns / getRun / saveRun / resetRuns   the runs, in memory (newest first)
//   runInsightAgent   the durable activity insight_workflow.bal calls: asks the agent, records the insight
//
// An insight from a bank event is listed at once; an answer to a question is listed once the banker saves it.

import ballerina/http;
import ballerina/time;
import ballerina/uuid;
import ballerina/workflow;
import insight_workflows.agents;

configurable string dataApiUrl = "http://127.0.0.1:8097";

final http:Client dataApi = check new (dataApiUrl, timeout = 30);

# One investigation by the Card offer agent.
public type InsightRun record {|
    string insightId;
    string 'source;           // EVENT | QUESTION
    json event = ();          // the bank event that triggered it (EVENT)
    string? question = ();    // the banker's question (QUESTION)
    string startedAt;
    string status;            // RUNNING | DONE | FAILED
    json result = ();         // the agent's insight
    string? failure = ();
    boolean saved;            // listed among the insights
    string? finishedAt = ();
|};

# The workflow's input.
public type InsightInput record {|
    string insightId;
|};

isolated map<InsightRun> runs = {};

public isolated function newRun(json event, string? question) returns InsightRun {
    InsightRun run = {
        insightId: "INS-" + uuid:createType4AsString().substring(0, 6).toUpperAscii(),
        'source: question is string && question.trim() != "" ? "QUESTION" : "EVENT",
        event,
        question,
        startedAt: time:utcToString(time:utcNow()),
        status: "RUNNING",
        saved: !(question is string && question.trim() != "")
    };
    lock {
        runs[run.insightId] = run.clone();
    }
    return run;
}

public isolated function listRuns() returns InsightRun[] {
    lock {
        InsightRun[] all = from InsightRun r in runs order by r.startedAt descending select r;
        return all.clone();
    }
}

public isolated function getRun(string insightId) returns InsightRun? {
    lock {
        return runs[insightId].clone();
    }
}

public isolated function saveRun(string insightId) returns InsightRun|error {
    lock {
        InsightRun? r = runs[insightId];
        if r is () {
            return error(string `No insight ${insightId}`);
        }
        r.saved = true;
        return r.clone();
    }
}

public isolated function resetRuns() {
    lock {
        runs.removeAll();
    }
}

isolated function finish(string insightId, json result, string? failure) {
    lock {
        InsightRun? r = runs[insightId];
        if r is InsightRun {
            r.status = failure is () ? "DONE" : "FAILED";
            r.result = result.clone();
            r.failure = failure;
            r.finishedAt = time:utcToString(time:utcNow());
        }
    }
}

# The bank events detected now, newest first, each with the insight already made from it (insightId, status).
public function bankEvents() returns json|error {
    json feed = check dataApi->get("/events");
    json[] events = check (check feed.events).ensureType();
    map<InsightRun> byEvent = {};
    foreach InsightRun r in listRuns().reverse() {      // oldest first, so the newest run per event wins
        json|error id = r.event.id;
        if id is string {
            byEvent[id] = r;
        }
    }
    json[] out = [];
    foreach json e in events {
        map<json> m = check e.cloneWithType();
        json|error id = e.id;
        InsightRun? r = id is string ? byEvent[id] : ();
        m["insightId"] = r is InsightRun ? r.insightId : ();
        m["insightStatus"] = r is InsightRun ? r.status : ();
        out.push(m);
    }
    return {asOf: check feed.asOf, events: out};
}

# One detected event by its id.
public function findEvent(string eventId) returns json|error {
    json feed = check dataApi->get("/events");
    json[] events = check (check feed.events).ensureType();
    foreach json e in events {
        json|error id = e.id;
        if id is string && id == eventId {
            return e;
        }
    }
    return error(string `No bank event ${eventId} right now`);
}

# Asks the Card offer agent about the run's event or question and records the insight (or why it failed).
# Returns true when an insight was written.
@workflow:Activity
public function runInsightAgent(string insightId) returns boolean|error {
    InsightRun? run = getRun(insightId);
    if run is () {
        return error(string `No insight run ${insightId}`);
    }
    json|error result = agents:runInsight(insightId, run.event, run.question);
    if result is error {
        finish(insightId, (), result.message());
        return false;
    }
    finish(insightId, result, ());
    return true;
}

# A department dashboard's numbers and lists (core | lending), from the curated data API.
public function overview(string department) returns json|error {
    return dataApi->get(string `/overview/${department}`);
}
