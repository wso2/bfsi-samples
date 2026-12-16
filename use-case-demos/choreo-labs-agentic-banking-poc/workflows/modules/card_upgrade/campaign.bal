// card_upgrade: the promotion campaign's results, for the campaign view in the UI.
// Kept in memory for the demo; a table in a real deployment.

import ballerina/time;

isolated map<Campaign> campaigns = {};

public isolated function startCampaignRun(string campaignId, string promoId) {
    Campaign c = {campaignId, promoId, offer: (), startedAt: time:utcToString(time:utcNow()), status: "RUNNING", rows: [],
        dataMode: getDataMode()};
    lock {
        campaigns[campaignId] = c.clone();
    }
}

isolated function setCampaignOffer(string campaignId, string summary) {
    lock {
        Campaign? c = campaigns[campaignId];
        if c is Campaign {
            c.offer = summary;
        }
    }
}

isolated function setCampaignTargets(string campaignId, int population, string[] searches, string reasoning) {
    string[] s = searches.clone();
    lock {
        Campaign? c = campaigns[campaignId];
        if c is Campaign {
            c.population = population;
            c.searches = s.clone();
            c.targeting = reasoning;
        }
    }
}

// The agent's raw tool-call log, shown under the campaign on the Insights page. Kept here, not in the workflow's
// history: the activity returns only the checked findings.
isolated function setCampaignRawLog(string campaignId, json rawLog, json agentRun = ()) {
    json log = rawLog is json[] ? rawLog.clone() : [];
    json run = agentRun is map<json> ? agentRun.clone() : ();
    lock {
        Campaign? c = campaigns[campaignId];
        if c is Campaign {
            c.rawLog = log.clone();
            c.agentRun = run.clone();
        }
    }
}

# One row per customer: a retried activity replaces the customer's row instead of adding a second one.
isolated function addCampaignRow(string campaignId, CampaignRow row) {
    CampaignRow r = row.clone();
    lock {
        Campaign? c = campaigns[campaignId];
        if c is Campaign {
            int? at = ();
            foreach int i in 0 ..< c.rows.length() {
                if c.rows[i].customerId == r.customerId {
                    at = i;
                }
            }
            if at is int {
                c.rows[at] = r.clone();
            } else {
                c.rows.push(r.clone());
            }
        }
    }
}

# Records what happened for one customer (e.g. "Upgrade offer sent", case ID).
public isolated function setCampaignAction(string campaignId, string customerId, string action, string? caseId) {
    lock {
        Campaign? c = campaigns[campaignId];
        if c is Campaign {
            foreach CampaignRow r in c.rows {
                if r.customerId == customerId {
                    r.action = action;
                    r.caseId = caseId;
                }
            }
        }
    }
}

isolated function failCampaignRun(string campaignId, string reason) {
    lock {
        Campaign? c = campaigns[campaignId];
        if c is Campaign {
            c.status = "FAILED";
            c.failure = reason;
        }
    }
}

public isolated function completeCampaignRun(string campaignId) {
    lock {
        Campaign? c = campaigns[campaignId];
        if c is Campaign {
            c.status = "COMPLETED";
        }
    }
}

public isolated function listCampaigns() returns Campaign[] {
    Campaign[] all;
    lock {
        all = campaigns.toArray().clone();
    }
    return from Campaign c in all
        order by c.startedAt descending
        select c;
}

public isolated function resetCampaigns() {
    lock {
        campaigns.removeAll();
    }
}

// The data mode a campaign was started with (the setting at the time), so a retried activity keeps it.
isolated function campaignDataMode(string campaignId) returns string {
    lock {
        Campaign? c = campaigns[campaignId];
        return c is Campaign && c.dataMode != "" ? c.dataMode : getDataMode();
    }
}
