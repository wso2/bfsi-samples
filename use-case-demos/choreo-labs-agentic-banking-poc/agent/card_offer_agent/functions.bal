import ballerina/ai;

# The agent's answer as a JSON object. When it is not valid JSON (e.g. a stray quote inside a string), the model
# rewrites it once as valid JSON, with the same values and no tools.
#
# + answer - the agent's answer as it came back
# + return - the answer as JSON, or an error if the rewrite is not valid JSON either
function toJsonAnswer(string answer) returns json|error {
    json|error parsed = parseJsonObject(answer);
    if parsed is json {
        return parsed;
    }
    ai:ChatUserMessage request = {
        role: ai:USER,
        content: "The text below should be one JSON object but is not valid JSON. Rewrite it as one valid JSON object "
            + "with the same fields and values. Do not shorten any list, never write \"...\", do not add or change any value, "
            + "and reply with ONLY the JSON.\n\n" + answer
    };
    ai:ChatAssistantMessage reply = check anthropicModelprovider->chat(request);
    return parseJsonObject(reply.content ?: "");
}

# The JSON object in a text: from its first "{" to its last "}".
#
# + text - the text
# + return - the parsed object, or an error
function parseJsonObject(string text) returns json|error {
    int? first = text.indexOf("{");
    int? last = text.lastIndexOf("}");
    if first is () || last is () || last < first {
        return error(string `The agent did not return JSON: ${text.substring(0, text.length() < 300 ? text.length() : 300)}`);
    }
    return text.substring(first, last + 1).fromJsonString();
}
