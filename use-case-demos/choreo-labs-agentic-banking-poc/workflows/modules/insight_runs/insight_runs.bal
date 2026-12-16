// Insight runs and the bank's events for the Insights page and the department dashboards.
//
//   bankEvents()   the events the curated layer's data API detects now (data/pipeline/data_api.py)
//   overview()     a department dashboard's numbers and lists
//   listRuns / getRun / resetRuns   insight runs, in memory (none are started in this demo: the agent only
//                  screens promotions)

import ballerina/http;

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

isolated map<InsightRun> runs = {};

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

public isolated function resetRuns() {
    lock {
        runs.removeAll();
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

# A department dashboard's numbers and lists (core | lending), from the curated data API.
public function overview(string department) returns json|error {
    return dataApi->get(string `/overview/${department}`);
}
