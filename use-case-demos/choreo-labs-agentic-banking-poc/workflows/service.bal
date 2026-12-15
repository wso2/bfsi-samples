// The demo's HTTP API and screens (root module). Starts workflows from the
// demo modules and proxies the workflow management API for human tasks.
//
//   GET  /                         → demo UI (control panel, customer's phone, officer console, case timeline)
//   GET  /api/control/sample-promo → the offer the demo introduces (FreshLane, 20% on Saturdays, Platinum)
//   POST /api/control/publish-promo → publish an offer to the bank, then start the promotion campaign
//                                    (promotion_campaign_workflow.bal) for it
//   GET  /api/campaigns            → campaigns with the agent's verdict per customer
//   GET  /api/cases                → all cases
//   GET  /api/cases/{id}/timeline  → audit timeline of one case
//   GET  /api/customers/{id}/inbox → card, notifications and pending offers (human tasks) for the customer app
//   GET  /api/tasks?role=…         → pending human tasks for a role (officer console)
//   POST /api/tasks/{id}/complete  → complete a human task (customer reply or officer decision)
//   POST /api/control/purchase     → simulate a card purchase
//   POST /api/control/reset        → reset bank data and demo state

import ballerina/http;
import ballerina/io;
import ballerina/log;
import ballerina/time;
import ballerina/uuid;
import ballerina/workflow.management.rest as _;
import insight_workflows.bank;
import insight_workflows.cases;
import insight_workflows.card_upgrade;
import insight_workflows.context_engine;
import insight_workflows.insight_runs;
import insight_workflows.pii;

configurable int servicePort = 9090;
configurable string managementUrl = "http://localhost:8234";

final http:Client management = check new (managementUrl);

type StartRequest record {|
    string customerId;
|};

type InsightRunRequest record {|
    string? eventId = ();
    string? question = ();
|};

type CompleteRequest record {|
    string role;
    string userId;
    json result;
|};

type PurchaseRequest record {|
    string customerId;
    string merchantRaw;
    decimal amount;
    string weekday;
    string postedAt;
|};

function newCaseId() returns string {
    return "CASE-" + uuid:createType4AsString().substring(0, 6).toUpperAscii();
}

function openCase(string caseId, string workflowId, string demo, string customerId) returns cases:CaseInfo {
    cases:CaseInfo info = {
        caseId,
        workflowId,
        demo,
        customerId,
        startedAt: time:utcToString(time:utcNow()),
        status: "RUNNING",
        outcome: ()
    };
    cases:registerCase(info);
    return info;
}

// The task list from the management API leaves out each task's input (customerId, message,
// savings), so fetch each pending task's detail, which carries it as `taskInput`.
function pendingTasks(string role, string userId) returns json|error {
    map<string> headers = {"x-user-roles": role, "x-user-id": userId};
    json list = check management->get("/workflow/human-tasks?status=PENDING", headers);
    json[] summaries = [];
    if list is json[] {
        summaries = list;
    } else if list is map<json> && list["items"] is json[] {
        summaries = <json[]>list["items"];
    }
    json[] detailed = [];
    foreach json summary in summaries {
        if summary is map<json> && summary["taskId"] is string {
            string id = <string>summary["taskId"];
            json|error detail = management->get(string `/workflow/human-tasks/${id}`, headers);
            detailed.push(detail is json ? detail : summary);
        } else {
            detailed.push(summary);
        }
    }
    return detailed;
}

// CORS: the demo UI runs locally in the browser (file:// or another port) and calls this API.
@http:ServiceConfig {
    cors: {
        allowOrigins: ["*"],
        allowHeaders: ["Content-Type", "Authorization"],
        allowMethods: ["GET", "POST", "OPTIONS"]
    }
}
service / on new http:Listener(servicePort) {

    resource function get .() returns http:Response|error {
        string html = check io:fileReadString("ui/index.html");
        http:Response res = new;
        res.setTextPayload(html, "text/html");
        return res;
    }

    // Team dashboards: Marketing (publish a promotion, the agent's live work, insights) and the Card Centre
    // (approve customers' upgrade requests, insights). One page, two teams, live from the APIs below.
    resource function get marketing() returns http:Response|error {
        return dashboardPage();
    }

    resource function get cards() returns http:Response|error {
        return dashboardPage();
    }

    // Department dashboards for Core banking (deposits, relationship managers) and Lending (loans, collections).
    resource function get core() returns http:Response|error {
        return dashboardPage();
    }

    resource function get lending() returns http:Response|error {
        return dashboardPage();
    }

    // The Card offer agent: the bank events (triggers) it reacts to and the insights it raises from them.
    resource function get insights() returns http:Response|error {
        return dashboardPage();
    }

    // The customer's mobile banking app on its own (the demo UI's phone, without the demo tabs).
    resource function get app() returns http:Response|error {
        string html = check io:fileReadString("ui/index.html");
        http:Response res = new;
        res.setTextPayload(html, "text/html");
        return res;
    }

    resource function get api/campaigns() returns card_upgrade:Campaign[] {
        return card_upgrade:listCampaigns();
    }

    // What the agent is doing right now (its tool calls), for the live view while a campaign runs.
    // ---------- Cases ----------
    resource function get api/cases() returns cases:CaseInfo[] {
        return cases:listCases();
    }

    resource function get api/cases/[string caseId]/timeline() returns cases:AuditEvent[] {
        return cases:timeline(caseId);
    }

    // ---------- Customer app ----------
    resource function get api/customers/[string customerId]/inbox() returns json|error {
        bank:Card card = check bank:getCard(customerId);
        bank:Notification[] notes = check bank:getNotifications(customerId);
        json tasks = check pendingTasks("CUSTOMER", customerId);
        return {card: card.toJson(), notifications: notes.toJson(), tasks: tasks};
    }

    // ---------- Customer names, for the staff dashboards ----------
    // GET /api/customers/names?keys=C-2077,R-3M8D → {"C-2077": {"customerId": "C-2077", "name": "Dilani Perera"}, ...}
    // Bank staff see names; the agents never do (they work with tokens and pseudonyms). A key the bank doesn't
    // know is left out.
    resource function get api/customers/names(string keys) returns map<json> {
        map<json> found = {};
        foreach string raw in re `,`.split(keys) {
            string key = raw.trim();
            if key == "" || found.hasKey(key) || found.length() >= 200 {
                continue;
            }
            string|error id = key.startsWith("R-") ? bank:customerForRef(key) : key;
            if id is error {
                continue;
            }
            bank:Customer|error c = bank:getCustomer(id);
            if c is bank:Customer {
                found[key] = {customerId: c.customerId, name: c.fullName};
            }
        }
        return found;
    }

    // ---------- Human tasks (customer app + officer console) ----------
    resource function get api/tasks(string role, string userId = "officer-1") returns json|error {
        return pendingTasks(role, userId);
    }

    resource function post api/tasks/[string taskId]/complete(CompleteRequest req) returns json|error {
        json response = check management->post(string `/workflow/human-tasks/${taskId}/complete`,
            {result: req.result}, {"x-user-roles": req.role, "x-user-id": req.userId});
        return response;
    }

    // ---------- Demo control ----------
    resource function post api/control/purchase(PurchaseRequest req) returns bank:CardTxn|error {
        bank:NewCardTxn txn = {postedAt: req.postedAt, weekday: req.weekday, merchantRaw: req.merchantRaw, amount: req.amount};
        return bank:addCardTxn(req.customerId, txn);
    }

    // The bank's promotion catalog, for the Marketing dashboard's Promotions section.
    // How the card offer agent reaches the bank's data for the next campaign: "combined", "curated" or "context_engine".
    resource function get api/settings/data\-mode() returns json => {mode: card_upgrade:getDataMode()};

    resource function put api/settings/data\-mode(@http:Payload DataModeRequest req) returns json|error {
        return {mode: check card_upgrade:setDataMode(req.mode)};
    }

    resource function get api/promotions() returns bank:PromotionNotice[]|error {
        return bank:getPromotionNotices();
    }

    resource function get api/control/sample\-promo() returns bank:NewPromotion|error {
        return bank:getSamplePromotion();
    }

    // Marketing publishes an offer → the bank stores it → the promotion campaign runs for it.
    resource function post api/control/publish\-promo(bank:NewPromotion promo) returns cases:CaseInfo|error {
        bank:PromotionNotice published = check bank:publishPromotion(promo);
        return startCampaign(published.promoId);
    }

    // ---------- The Card offer agent: bank events and a banker's questions → insights ----------
    // GET  /api/events                the bank events detected now (each with the insight made from it, if any)
    // GET  /api/insights              every insight run, newest first (saved ones are the insights list)
    // GET  /api/insights/{id}         one run
    // POST /api/insights/run          {eventId} or {question}: the agent investigates (insight_workflow.bal)
    // POST /api/insights/{id}/save    keep an answered question as an insight
    resource function get api/events() returns json|error {
        return insight_runs:bankEvents();
    }

    resource function get api/overview/[string department]() returns json|error {
        if department != "core" && department != "lending" {
            return error("No dashboard for " + department);
        }
        return insight_runs:overview(department);
    }

    resource function get api/insights() returns insight_runs:InsightRun[] {
        return insight_runs:listRuns();
    }

    resource function get api/insights/[string insightId]() returns insight_runs:InsightRun|http:NotFound {
        insight_runs:InsightRun? r = insight_runs:getRun(insightId);
        return r is () ? http:NOT_FOUND : r;
    }

    resource function post api/insights/run(InsightRunRequest req) returns insight_runs:InsightRun|error {
        string question = (req.question ?: "").trim();
        json event = ();
        if req.eventId is string {
            event = check insight_runs:findEvent(<string>req.eventId);
        } else if question == "" {
            return error("Give a bank event (eventId) or a question.");
        }
        insight_runs:InsightRun run = insight_runs:newRun(event, question == "" ? () : question);
        _ = start runInsight(run.insightId);   // the Card offer agent's run, in the background (no durable workflow in this demo)
        return run;
    }

    resource function post api/insights/[string insightId]/save() returns insight_runs:InsightRun|error {
        return insight_runs:saveRun(insightId);
    }

    // Reset the demo: undo everything it created or changed, and leave the source data as it is. Running
    // workflows are stopped (which closes their open approvals), the bank goes back to its seed data (no published
    // promotions, cards as issued, no notifications), the dashboards' cases, campaigns and insights are cleared, and
    // the curated layer and the Context Engine follow (offer history cleared, removed promotions deleted).
    resource function post api/control/reset() returns json|error {
        int stopped = stopRunningWorkflows();
        check bank:reset();
        cases:resetAll();
        card_upgrade:resetCampaigns();
        insight_runs:resetRuns();
        pii:resetTokens();
        json curated = context_engine:resetDemoData();
        return {reset: true, workflowsStopped: stopped, curated};
    }
}

// Terminates every running workflow on this service (card upgrades waiting for a customer or the Card Centre,
// promotion campaigns, insight runs), through the workflow management API. Returns how many it stopped.
function stopRunningWorkflows() returns int {
    map<string> headers = {"x-user-id": "demo-reset", "x-user-roles": "CARD_OFFICER"};
    int stopped = 0;
    foreach int round in 0 ..< 5 {
        json|error page = management->get("/workflow/workflows?status=RUNNING&limit=100", headers);
        if page !is map<json> || page["items"] !is json[] {
            break;
        }
        json[] items = <json[]>page["items"];
        if items.length() == 0 {
            break;
        }
        foreach json item in items {
            if item is map<json> && item["workflowId"] is string {
                string id = <string>item["workflowId"];
                json|error r = management->post(string `/workflow/workflows/${id}/terminate`, {"reason": "Demo reset"}, headers);
                if r is error {
                    log:printWarn("Could not stop a workflow on reset", workflowId = id, reason = r.message());
                } else {
                    stopped += 1;
                }
            }
        }
    }
    return stopped;
}

function dashboardPage() returns http:Response|error {
    string html = check io:fileReadString("ui/dashboard.html");
    http:Response res = new;
    res.setTextPayload(html, "text/html");
    return res;
}


type DataModeRequest record {|
    string mode;
|};

// The Card offer agent's run for POST /api/insights/run, outside a durable workflow (insight_workflow.bal is parked).
function runInsight(string insightId) {
    boolean|error r = insight_runs:runInsightAgent(insightId);
    if r is error {
        log:printError("insight run failed", insightId = insightId, 'error = r);
    }
}
