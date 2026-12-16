// pii: personal-data masking. Every value an agent sees about a customer goes
// through here first. Agents work with tokens such as CUST-1A2B3C; tools turn
// tokens back into real IDs only when they call a bank system, and the customer's
// name is added to messages by code, never by the model.

import ballerina/crypto;
import insight_workflows.util;

# Keys the tokens: the same value always gets the same token (so case IDs stay the same across restarts), and
# without the key a token can't be worked back to its value.
configurable string tokenKey = "demo-token-key-change-me";

// One map for both directions ("t:<token>" → value, "v:<kind:value>" → token),
// because an isolated lock may touch only one restricted variable.
isolated map<string> tokenStore = {};

# Returns a stable token for a sensitive value, e.g. tokenize("CUST", "C-1042") → "CUST-1A2B3C4D".
#
# + kind - token prefix (CUST, CARD, TXN, NIC, NAME, PHONE, PAYEE …)
# + value - the real value
# + return - the token
public isolated function tokenize(string kind, string value) returns string {
    string key = "v:" + kind + ":" + value;
    string digest = (checkpanic crypto:hmacSha256((kind + ":" + value).toBytes(), tokenKey.toBytes())).toBase16().toUpperAscii();
    lock {
        string? existing = tokenStore[key];
        if existing is string {
            return existing;
        }
        // 8 hex characters (32 bits); on the rare collision with another value, a longer token instead of
        // overwriting the other value's mapping.
        int len = 8;
        string candidate = kind + "-" + digest.substring(0, len);
        while tokenStore["t:" + candidate] is string && tokenStore["t:" + candidate] != value && len < digest.length() {
            len += 4;
            candidate = kind + "-" + digest.substring(0, len);
        }
        tokenStore["t:" + candidate] = value;
        tokenStore[key] = candidate;
        return candidate;
    }
}

# Turns a token back into the real value. Only tools and activities call this.
#
# + token - a token created by tokenize()
# + return - the real value, or an error for an unknown token
public isolated function detokenize(string token) returns string|error {
    lock {
        string? value = tokenStore["t:" + token];
        if value is string {
            return value;
        }
    }
    return error(string `Unknown token: ${token}`);
}

# Masks a person's name (full and each part, any case), NIC and mobile number in free text.
# Used for contact-centre notes, QR payment notes and chat messages.
#
# + text - free text that may contain personal data
# + fullName - the person's full name as the core system stores it
# + nic - their NIC (old or new format)
# + mobile - their mobile number (+94… or 07…)
# + return - the masked text
public isolated function maskPersonalText(string text, string fullName, string nic = "", string mobile = "") returns string {
    string nameToken = tokenize("NAME", fullName);
    string out = util:replaceIgnoreCase(text, fullName, nameToken);
    foreach string part in util:words(fullName) {
        if part.length() >= 3 {
            out = util:replaceIgnoreCase(out, part, nameToken);
        }
    }
    if nic.length() > 0 {
        out = util:replaceIgnoreCase(out, nic, tokenize("NIC", nic));
    }
    if mobile.length() > 0 {
        out = util:replaceLiteral(out, mobile, tokenize("PHONE", mobile));
        // the same number written locally: +9477… → 077…
        if mobile.startsWith("+94") {
            out = util:replaceLiteral(out, "0" + mobile.substring(3), tokenize("PHONE", mobile));
        }
    }
    return out;
}

public isolated function resetTokens() {
    lock {
        tokenStore.removeAll();
    }
}
