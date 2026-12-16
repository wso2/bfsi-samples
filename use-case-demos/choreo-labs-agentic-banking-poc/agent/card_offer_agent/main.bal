import ballerina/http;
import ballerina/observe;

listener http:Listener httpDefaultListener = http:getDefaultListener();

service /promotion\-insight on httpDefaultListener {
    resource function post .(@http:Payload json payload) returns json|error {
        // Agent Manager shows this request as a workflow step in the run's trace (not unclassified).
        error? kindTagged = observe:addTagToSpan("traceloop.span.kind", "workflow");
        error? nameTagged = observe:addTagToSpan("traceloop.entity.name", "Promotion insight request");
        if kindTagged is error || nameTagged is error {
            // Tracing is off (e.g. run without Agent Manager): nothing to label.
        }
        do {
            // One conversation per promotion run (the workflow's sessionId), so runs don't share memory.
            string sessionId = payload is map<json> && payload["sessionId"] is string ? <string>payload["sessionId"] : "default";
            string answer = check cardOfferAgent.run(string `Answer the request.

Request payload:
${payload.toJsonString()}`, sessionId);
            json result = check toJsonAnswer(answer);
            return result;
        } on fail error err {
            // The caller (the workflow) sees and logs the real cause.
            return error(string `Card Offer Agent failed: ${err.message()}`, err);
        }
    }
}
