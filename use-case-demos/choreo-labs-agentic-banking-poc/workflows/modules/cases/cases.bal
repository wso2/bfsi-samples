// cases: the case register, the audit timeline shown in the demo UI,
// "don't nag" suppression and the feedback store. Shared by every workflow.
// Kept in memory for the demo; swap for database tables in a real deployment.

import ballerina/log;
import ballerina/time;

# One insight case = one run of an insight workflow for one customer.
public type CaseInfo record {|
    string caseId;
    string workflowId;
    string demo;
    string customerId;
    string startedAt;
    string status;
    string? outcome;
|};

# One line on a case's timeline.
public type AuditEvent record {|
    string caseId;
    string at;
    # SYSTEM | AGENT | CODE | HUMAN | WORKFLOW
    string actor;
    string step;
    string summary;
    json detail;
|};

isolated AuditEvent[] auditLog = [];
isolated map<CaseInfo> caseRegister = {};
isolated map<string> suppressedUntil = {};   // "<customerId>:<offerType>" → ISO time
isolated json[] feedbackStore = [];          // outcomes the agents can learn from

# Adds a line to a case's timeline.
#
# + caseId - the case
# + actor - SYSTEM | AGENT | CODE | HUMAN | WORKFLOW
# + step - short step name shown in bold
# + summary - one plain sentence
# + detail - structured evidence (agent output, tool results…)
public isolated function audit(string caseId, string actor, string step, string summary, json detail = ()) {
    AuditEvent event = {
        caseId: caseId,
        at: time:utcToString(time:utcNow()),
        actor: actor,
        step: step,
        summary: summary,
        detail: detail.clone()
    };
    lock {
        auditLog.push(event.clone());
    }
    log:printInfo(string `[${caseId}] ${actor} · ${step} · ${summary}`);
}

isolated function allAuditEvents() returns AuditEvent[] {
    lock {
        return auditLog.clone();
    }
}

public isolated function timeline(string caseId) returns AuditEvent[] {
    return from AuditEvent e in allAuditEvents()
        where e.caseId == caseId
        select e;
}

public isolated function registerCase(CaseInfo info) {
    lock {
        caseRegister[info.caseId] = info.clone();
    }
}

# True when a case with this ID was ever opened (the sweep uses this so it never opens a duplicate).
public isolated function caseExists(string caseId) returns boolean {
    lock {
        return caseRegister.hasKey(caseId);
    }
}

public isolated function updateCase(string caseId, string status, string? outcome = ()) {
    lock {
        CaseInfo? c = caseRegister[caseId];
        if c is CaseInfo {
            c.status = status;
            c.outcome = outcome;
        }
    }
}

public isolated function listCases() returns CaseInfo[] {
    CaseInfo[] all;
    lock {
        all = caseRegister.toArray().clone();
    }
    return from CaseInfo c in all
        order by c.startedAt descending
        select c;
}

# Stops the same offer being sent to the same customer for a number of days.
public isolated function suppressOfferFor(string customerId, string offerType, int days) {
    time:Utc until = time:utcAddSeconds(time:utcNow(), <decimal>(days * 86400));
    string untilIso = time:utcToString(until);
    lock {
        suppressedUntil[customerId + ":" + offerType] = untilIso;
    }
}

public isolated function offerSuppressed(string customerId, string offerType) returns boolean {
    string? untilIso;
    lock {
        untilIso = suppressedUntil[customerId + ":" + offerType];
    }
    if untilIso is () {
        return false;
    }
    time:Utc|error until = time:utcFromString(untilIso);
    if until is error {
        return false;
    }
    return time:utcDiffSeconds(until, time:utcNow()) > 0d;
}

public isolated function recordFeedback(json item) {
    lock {
        feedbackStore.push(item.clone());
    }
}

public isolated function recentFeedback() returns json[] {
    lock {
        return feedbackStore.clone();
    }
}

public isolated function resetAll() {
    lock {
        auditLog.removeAll();
    }
    lock {
        caseRegister.removeAll();
    }
    lock {
        suppressedUntil.removeAll();
    }
    lock {
        feedbackStore.removeAll();
    }
}
