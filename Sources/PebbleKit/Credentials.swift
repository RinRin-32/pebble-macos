import Foundation

extension String {
    /// For showing: passwords, keys and tokens in it are replaced by a mark.
    ///
    /// The same patterns in the same order as pebble's `redact_credentials.js`; a
    /// change there belongs here too. Only for what is shown, not a wall: what no
    /// pattern knows stays. Never for the text on an approval card, where it could
    /// hide a part of what the person approves.
    public var hidingCredentials: String {
        guard Credentials.perhaps.finds(in: self) else { return self }
        var text = Credentials.keys(in: self as NSString)
        text = Credentials.passwords(in: text as NSString)
        for (pattern, mark) in Credentials.marks { text = pattern.replace(in: text, by: mark) }
        return text
    }
}

extension String {
    /// As a tool printed it, but without colours and credentials. The colours go
    /// first: inside a name or a key they would hide it from the patterns.
    var asOutput: String { withoutTerminalCodes.hidingCredentials.showingHidden }

    /// The same as `stripAnsi` of the web page.
    var withoutTerminalCodes: String {
        contains("\u{1B}") ? Credentials.terminalCode.replace(in: self, by: "") : self
    }
}

private enum Credentials {
    struct Pattern: Sendable {
        let expression: NSRegularExpression
        init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
            // The patterns are fixed, and a test goes through all of them.
            expression = try! NSRegularExpression(pattern: pattern, options: options)
        }
        func finds(in text: String) -> Bool { first(in: text as NSString, from: 0) != nil }
        func first(in text: NSString, from start: Int) -> NSRange? {
            let rest = NSRange(location: start, length: text.length - start)
            return expression.firstMatch(in: text as String, options: .withTransparentBounds, range: rest)?.range
        }
        func all(in text: NSString, from start: Int) -> [NSRange] {
            let rest = NSRange(location: start, length: text.length - start)
            return expression.matches(in: text as String, options: .withTransparentBounds, range: rest).map(\.range)
        }
        func replace(in text: String, by mark: String) -> String {
            let all = NSRange(location: 0, length: (text as NSString).length)
            return expression.stringByReplacingMatches(in: text, range: all, withTemplate: mark)
        }
    }

    static let terminalCode = Pattern(
        #"\x1B(?:\[[0-9;?]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)?|[()#][A-Za-z0-9]|.)"#)

    /// Has to find something wherever one of the others would.
    static let perhaps = Pattern(#"[='"@]|-----(?:BEGIN|END)|sk-|ghp_|gho_|AKIA|AIza|bearer"#, .caseInsensitive)

    private static let kind = #"\s+(?:RSA\s+|EC\s+|OPENSSH\s+|PGP\s+)?PRIVATE\s+KEY-----"#
    private static let keyBegin = Pattern("-----BEGIN" + kind)
    private static let keyEnd = Pattern("-----END" + kind)
    /// Differs from the web page: output that still runs may have only one end of a key.
    private static let keyWithoutBegin = Pattern(#"\A[A-Za-z0-9+/=\s]*-----END"# + kind)
    /// A key without its end, and only whole lines of it. The next line can be
    /// `api_key=…`: without its beginning nobody would know that as a secret.
    private static let keyWithoutEnd = {
        let line = #"(?:(?:[ \tA-Za-z0-9+/]|\\n)*+={0,2}[ \t]*+|(?:Proc-Type|DEK-Info|Version|Comment):[^\n]*+)"#
        return Pattern("-----BEGIN" + kind + "(?:" + line + #"\r?\n)*+(?:"# + line + #"\z)?"#)
    }()

    private static let user = Pattern(
        #"(?:postgresql|mysql|mongodb|rediss?|amqps?|sqlite|https?)(?:\+[a-z0-9]*)?://[^:@\s]+:"#, .caseInsensitive)
    private static let passwordEnd = Pattern(#"[@\s]"#)

    private static let secretNames =
        "api_key|apikey|api_secret|secret_key|secret|password|passwd|token|access_token|refresh_token|auth_token"
        + "|private_key|client_secret|webhook_secret|signing_key|encryption_key|x_api_key|x-api-key|authorization"

    static let marks: [(Pattern, String)] = [
        (Pattern(#"sk-proj-[a-zA-Z0-9\-]{20,}"#), "[REDACTED:api_key]"),
        (Pattern("sk-[a-zA-Z0-9]{20,}"), "[REDACTED:api_key]"),
        (Pattern("gh[po]_[a-zA-Z0-9]{36}"), "[REDACTED:api_key]"),
        (Pattern("AKIA[0-9A-Z]{16}"), "[REDACTED:api_key]"),
        (Pattern(#"AIza[a-zA-Z0-9_\-]{35}"#), "[REDACTED:api_key]"),
        (Pattern(#"Bearer\s+[a-zA-Z0-9._~+/=\-]{20,}"#, .caseInsensitive), "[REDACTED:api_key]"),
        (
            Pattern(
                "(?:(?:access|refresh|auth|api|session|bearer|secret)_?token|(?<![a-zA-Z0-9_])token)=[a-zA-Z0-9]{20,}"),
            "[REDACTED:api_key]"
        ),
        (
            Pattern(
                "(?:(?:api|secret|session|auth|encryption|signing|private|public|access|secret_access"
                    + "|aws_secret_access)_?key|(?<![a-zA-Z0-9_])key)=[a-zA-Z0-9]{20,}"),
            "[REDACTED:api_key]"
        ),
        (Pattern(#"(api_key|apiKey|api-key|(?<![a-zA-Z0-9_])token|secret|password|auth)=[^&\s"]+"#), "$1=***"),
        (Pattern(#"(["'](?:api_key|apiKey|api-key|token)["']\s*:\s*["'])([^"']*)(['"])"#, .caseInsensitive), "$1***$3"),
        (Pattern(#"(""# + "(?:\(secretNames))" + #""\s*:\s*")[^"]{8,}""#, .caseInsensitive), #"$1[REDACTED:secret]""#),
        (Pattern("('(?:\(secretNames))'" + #"\s*:\s*')[^']{8,}'"#, .caseInsensitive), "$1[REDACTED:secret]'"),
        // NAME=value, where a word of the name says that it is secret.
        (
            Pattern(
                #"(?<![A-Z_0-9])([0-9_]*(?=[A-Z][A-Z_0-9]+=)"#
                    + #"(?:(?=[A-Z])(?:[A-Z_0-9]*_)?(?:SECRET|TOKEN|PASSWORD|CREDENTIAL|DSN|KEY)(?:_[A-Z_0-9]*)?"#
                    + #"|DATABASE_URL|PEBBLE_DB_URL|DB_URL))=\S+"#),
            "$1=[REDACTED:secret]"
        ),
    ]

    static func keys(in text: NSString) -> String {
        var places: [NSRange] = []
        var start = 0
        if let end = keyWithoutBegin.first(in: text, from: 0) {
            places.append(end)
            start = end.upperBound
        }
        while let begin = keyBegin.first(in: text, from: start),
            let end = keyEnd.first(in: text, from: begin.upperBound)
        {
            start = end.upperBound
            places.append(NSRange(location: begin.location, length: start - begin.location))
        }
        places += keyWithoutEnd.all(in: text, from: start)
        return cut(places, from: text, mark: "[REDACTED:private_key]")
    }

    /// In `scheme://user:password@host`.
    static func passwords(in text: NSString) -> String {
        var places: [NSRange] = []
        var (start, end) = (0, -1)
        while let user = user.first(in: text, from: start) {
            start = user.upperBound
            if end < start {
                guard let stop = passwordEnd.first(in: text, from: start) else { break }
                end = stop.location
            }
            if end > start, text.character(at: end) == UInt16(UInt8(ascii: "@")) {
                places.append(NSRange(location: start, length: end - start))
                start = end + 1
            }
        }
        return cut(places, from: text, mark: "[REDACTED:password]")
    }

    private static func cut(_ places: [NSRange], from text: NSString, mark: String) -> String {
        let result = NSMutableString(string: text)
        for place in places.reversed() { result.replaceCharacters(in: place, with: mark) }
        return result as String
    }
}
