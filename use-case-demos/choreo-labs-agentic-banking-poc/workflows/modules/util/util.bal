// util: small text and money helpers used by every module.

# Replaces every occurrence of `find` in `text` with `repl` (plain text, case-sensitive).
public isolated function replaceLiteral(string text, string find, string repl) returns string {
    if find.length() == 0 {
        return text;
    }
    string out = "";
    int pos = 0;
    while true {
        int? idx = text.indexOf(find, pos);
        if idx is () {
            break;
        }
        out += text.substring(pos, idx) + repl;
        pos = idx + find.length();
    }
    return out + text.substring(pos);
}

# Like replaceLiteral, but ignores upper/lower case ("KAVIN", "kavin", "Kavin").
public isolated function replaceIgnoreCase(string text, string find, string repl) returns string {
    if find.length() == 0 {
        return text;
    }
    string lowerText = text.toLowerAscii();
    string lowerFind = find.toLowerAscii();
    string out = "";
    int pos = 0;
    while true {
        int? idx = lowerText.indexOf(lowerFind, pos);
        if idx is () {
            break;
        }
        out += text.substring(pos, idx) + repl;
        pos = idx + find.length();
    }
    return out + text.substring(pos);
}

# Formats an amount as "LKR 12,940".
public isolated function lkr(decimal amount) returns string {
    int whole = <int>amount.round();
    boolean negative = whole < 0;
    string digits = (negative ? -whole : whole).toString();
    string grouped = "";
    int count = 0;
    int i = digits.length() - 1;
    while i >= 0 {
        grouped = digits.substring(i, i + 1) + grouped;
        count += 1;
        if count % 3 == 0 && i > 0 {
            grouped = "," + grouped;
        }
        i -= 1;
    }
    return (negative ? "-LKR " : "LKR ") + grouped;
}

public isolated function equalsIgnoreCase(string a, string b) returns boolean {
    return a.toLowerAscii() == b.toLowerAscii();
}

public isolated function containsIgnoreCase(string text, string part) returns boolean {
    return text.toLowerAscii().includes(part.toLowerAscii());
}

public isolated function includesAny(string text, string[] needles) returns boolean {
    foreach string w in needles {
        if text.includes(w) {
            return true;
        }
    }
    return false;
}

# Splits text on spaces, dropping empty parts.
public isolated function words(string text) returns string[] {
    string[] out = [];
    string current = "";
    foreach string ch in text {
        if ch == " " {
            if current.length() > 0 {
                out.push(current);
            }
            current = "";
        } else {
            current += ch;
        }
    }
    if current.length() > 0 {
        out.push(current);
    }
    return out;
}

# Converts an old 10-character Sri Lankan NIC (YYDDDSSSSV) to the new 12-digit form (YYYYDDD0SSSS).
# Returns the input unchanged if it is already 12 digits.
public isolated function toNewNic(string nic) returns string {
    string n = nic.trim().toUpperAscii();
    if n.length() == 10 && (n.endsWith("V") || n.endsWith("X")) {
        return "19" + n.substring(0, 5) + "0" + n.substring(5, 9);
    }
    return n;
}
