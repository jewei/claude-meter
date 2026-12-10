import Foundation

/// Removes secrets and personal data from text before it reaches the UI, a log, or the disk.
///
/// Every error message and log line passes through ``redact(_:)``. The rules run in order, and
/// earlier rules handle the more specific token formats.
///
/// Every rule is linear in the length of the text. A rule starts at a fixed word, or only at
/// the left edge of a run (a lookbehind), so a long run is not scanned again from each of its
/// positions. A repeated part that can fail after it has a bound, or is possessive (`++`) so
/// the expression cannot backtrack into it. `RedactorTests.longRunsRedactQuickly` measures
/// this for the shapes that broke it before.
public enum Redactor {
    public static let placeholder = "[redacted]"

    /// Longer text, in UTF-16 code units (the units of the regular expressions), is cut first,
    /// so a redaction always ends quickly. The UI, a log line, and Diagnostics never need more.
    public static let maximumLength = 16_384

    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let (head, isCut) = cut(text)
        let mask = triggerMask(for: head)
        if mask == 0 {
            guard isCut else { return head }
            return head.isEmpty ? "…" : head + " …"
        }

        var immutable: NSString?
        var mutable: NSMutableString?
        for rule in rules {
            guard (mask & rule.trigger) != 0 else { continue }
            if let mutable {
                rule.expression.replaceMatches(
                    in: mutable, range: NSRange(location: 0, length: mutable.length),
                    withTemplate: rule.template)
            } else {
                let ns = immutable ?? (head as NSString)
                immutable = ns
                let range = NSRange(location: 0, length: ns.length)
                if rule.expression.firstMatch(in: head, range: range) != nil {
                    let copy = NSMutableString(string: ns)
                    rule.expression.replaceMatches(
                        in: copy, range: NSRange(location: 0, length: copy.length),
                        withTemplate: rule.template)
                    mutable = copy
                }
            }
        }
        let result = (mutable as String?) ?? head
        // The rules see the end of the cut text as the end of the text, so a quoted secret
        // that lost its closing quote is still found. The ellipsis comes after them.
        guard isCut else { return result }
        return result.isEmpty ? "…" : result + " …"
    }

    /// At most ``maximumLength`` UTF-16 code units, without the last word, which the cut can
    /// split so that no rule finds it. The count is of code units, not of characters: one
    /// letter with a million combining marks is one character.
    private static func cut(_ text: String) -> (head: String, isCut: Bool) {
        // A UTF-8 count is fast, and it is never smaller than the UTF-16 count.
        guard text.utf8.count > maximumLength else { return (text, false) }
        let scalars = text.unicodeScalars
        var units = 0
        var lastSpace: String.UnicodeScalarView.Index?
        for index in scalars.indices {
            let scalar = scalars[index]
            units += scalar.utf16.count
            if units > maximumLength {
                return (lastSpace.map { String(scalars[..<$0]) } ?? "", true)
            }
            if scalar.properties.isWhitespace { lastSpace = index }
        }
        return (text, false)
    }

    // Bit flags for mathematically necessary ASCII preconditions of each redaction rule.
    private static let bitPEM: UInt32 = 1 << 0  // "-----"
    private static let bitSK: UInt32 = 1 << 1  // "sk-"
    private static let bitXAI: UInt32 = 1 << 2  // "xai-"
    private static let bitOIDC: UInt32 = 1 << 3  // "oidc-"
    private static let bitAIza: UInt32 = 1 << 4  // "AIza"
    private static let bitYA29: UInt32 = 1 << 5  // "ya29."
    private static let bitGoogle1: UInt32 = 1 << 6  // "1//"
    private static let bitJWT: UInt32 = 1 << 7  // "eyJ"
    private static let bitBearer: UInt32 = 1 << 8  // (?i)"be"
    private static let bitBasic: UInt32 = 1 << 9  // (?i)"ba"
    private static let bitColon: UInt32 = 1 << 10  // ':'
    private static let bitEquals: UInt32 = 1 << 11  // '='
    private static let bitUUID: UInt32 = 1 << 12  // >= 4 '-'
    private static let bitEmail: UInt32 = 1 << 13  // '@' and '.'
    private static let bitUsers: UInt32 = 1 << 14  // "/Users/"

    /// Single linear UTF-8 pass that computes which rule groups can possibly match `text`.
    /// On typical clean UI strings this returns 0, bypassing `NSString` bridging and all 23 regexes.
    private static func triggerMask(for text: String) -> UInt32 {
        var mask: UInt32 = 0
        var dashes = 0
        var consecutiveDashes = 0
        var hasAt = false
        var hasDot = false
        var prev3: UInt8 = 0
        var prev2: UInt8 = 0
        var prev1: UInt8 = 0
        for b in text.utf8 {
            switch b {
            case 0x3A:  // ':'
                mask |= bitColon
                consecutiveDashes = 0
            case 0x3D:  // '='
                mask |= bitEquals
                consecutiveDashes = 0
            case 0x40:  // '@'
                hasAt = true
                consecutiveDashes = 0
            case 0x2E:  // '.'
                hasDot = true
                consecutiveDashes = 0
                if prev3 == 0x61 && prev2 == 0x32 && prev1 == 0x39 {  // "a29."
                    mask |= bitYA29
                }
            case 0x2D:  // '-'
                dashes += 1
                consecutiveDashes += 1
                if dashes == 4 { mask |= bitUUID }
                if consecutiveDashes == 5 { mask |= bitPEM }
                if prev2 == 0x73 && prev1 == 0x6B { mask |= bitSK }  // "sk-"
                if prev3 == 0x78 && prev2 == 0x61 && prev1 == 0x69 { mask |= bitXAI }  // "xai-"
                if prev3 == 0x69 && prev2 == 0x64 && prev1 == 0x63 { mask |= bitOIDC }  // "idc-"
            case 0x2F:  // '/'
                consecutiveDashes = 0
                if prev2 == 0x31 && prev1 == 0x2F { mask |= bitGoogle1 }  // "1//"
                if prev3 == 0x65 && prev2 == 0x72 && prev1 == 0x73 { mask |= bitUsers }  // "ers/"
            case 0x61:  // 'a'
                consecutiveDashes = 0
                if prev3 == 0x41 && prev2 == 0x49 && prev1 == 0x7A { mask |= bitAIza }  // "AIza"
                if (prev1 | 0x20) == 0x62 { mask |= bitBasic }  // (?i)"ba"
            case 0x41:  // 'A'
                consecutiveDashes = 0
                if (prev1 | 0x20) == 0x62 { mask |= bitBasic }  // (?i)"bA"
            case 0x65, 0x45:  // 'e', 'E'
                consecutiveDashes = 0
                if (prev1 | 0x20) == 0x62 { mask |= bitBearer }  // (?i)"be"
            case 0x4A:  // 'J'
                consecutiveDashes = 0
                if prev2 == 0x65 && prev1 == 0x79 { mask |= bitJWT }  // "eyJ"
            default:
                consecutiveDashes = 0
            }
            prev3 = prev2
            prev2 = prev1
            prev1 = b
        }
        if hasAt && hasDot { mask |= bitEmail }
        return mask
    }

    private struct Rule {
        let trigger: UInt32
        let expression: NSRegularExpression
        let template: String

        init(_ trigger: UInt32, _ pattern: String, _ template: String = Redactor.placeholder) {
            self.trigger = trigger
            // The patterns are literals covered by tests, so a failure is a programming error.
            // swift-format-ignore: NeverUseForceTry
            expression = try! NSRegularExpression(pattern: pattern)
            self.template = template
        }
    }

    // Why each rule is linear is in its comment. "Ends the match" means that once the fixed
    // start matched, the run always succeeds, so the search goes on after it.
    private static let rules: [Rule] = [
        // PEM private keys, also inside JSON, where line breaks are `\n`. A key that the cut
        // ended runs to the end of the text. Starts at a fixed word; the key type has a bound,
        // and the lazy body always ends the match.
        Rule(
            bitPEM,
            #"-----BEGIN [A-Z ]{0,32}PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]{0,32}PRIVATE KEY-----|$)"#
        ),
        // Anthropic API and OAuth tokens. The run ends the match.
        Rule(bitSK, #"sk-ant-[A-Za-z0-9_-]+"#),
        // OpenAI API keys, such as `sk-proj-…`. The length keeps words like `sk-learn`. A run
        // of 16 or more ends the match; a shorter one fails within 16 characters.
        Rule(bitSK, #"\bsk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_-]{16,}"#),
        // xAI API keys.
        Rule(bitXAI, #"\bxai-[A-Za-z0-9_-]{16,}"#),
        // Grok OIDC tokens. The length keeps words like `oidc-client`.
        Rule(bitOIDC, #"\boidc-[A-Za-z0-9._~+/=-]{20,}"#),
        // Google API keys (`AIza…`) and OAuth tokens (`ya29.…`, `1//…`). Each starts at a
        // fixed prefix on a run edge; a shorter run fails within 20 characters.
        Rule(bitAIza, #"(?<![A-Za-z0-9_-])AIza[A-Za-z0-9_-]{20,}"#),
        Rule(bitYA29, #"(?<![A-Za-z0-9_-])ya29\.[A-Za-z0-9._~+/-]{20,}"#),
        Rule(bitGoogle1, #"(?<![A-Za-z0-9_-])1//[A-Za-z0-9._~+/-]{20,}"#),
        // JSON Web Tokens. Starts only at the left edge of a run, and the first two segments
        // are possessive, so a run of `eyJ` is scanned once, not once from each `eyJ`.
        Rule(bitJWT, #"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]++\.[A-Za-z0-9_-]++\.[A-Za-z0-9_-]+"#),
        // Authorization header values. Words that name the scheme, as in "Missing bearer
        // token", are not values. Starts at a fixed word; the spaces are possessive.
        Rule(
            bitBearer,
            #"(?i)\b(Bearer)\s++(?!(?:tokens?|auth|authentication|authorization|header|scheme|credentials?)\b)[A-Za-z0-9._~+/\-=]+"#,
            "$1 \(placeholder)"),
        Rule(bitColon, #"(?i)\b(Authorization:\s*+[A-Za-z]++)\s++[^\s,;]+"#, "$1 \(placeholder)"),
        // Basic credentials outside a header: Base64 with a digit, a symbol, or a lowercase
        // letter followed by an uppercase one, so `Basic authentication` stays. Starts at a
        // fixed word followed by spaces, so each run has at most one start.
        Rule(
            bitBasic,
            #"\b((?i:basic))\s++(?=[A-Za-z0-9+/]*(?:[0-9+/]|[a-z][A-Z]))[A-Za-z0-9+/]{8,}+={0,2}+(?![A-Za-z0-9+/=])"#,
            "$1 \(placeholder)"),
        // Session cookies, and every value of a cookie header. The value ends the match.
        Rule(
            bitEquals,
            #"(?i)\b(sessionKey=|WorkosCursorSessionToken=|sso(?:-rw)?=)[^;\s]+"#,
            "$1\(placeholder)"),
        Rule(bitColon, #"(?i)\b(Cookie:[ \t]*)[^\r\n]+"#, "$1\(placeholder)"),
        // Labeled secrets in JSON, escaped JSON, query strings, or prose, with any prefix:
        // `"access_token": "…"`, `{\"session_token\":\"…\"}`, `OPENAI_API_KEY=…`,
        // `"secret_key": "…"`. The rule has no left edge, so a prefix such as `OPENAI_` stays
        // in front of the match unchanged. A quoted value is taken to its closing quote, or to
        // the end of the text, so a value with spaces goes completely. An empty value stays
        // empty. In escaped JSON, an escaped backslash pair (`\\`) goes with the unit after it,
        // so an escaped quote in the value (`\\\"`) does not end it. Starts at a fixed word;
        // the spaces and the quoted value are possessive, and the value ends the match.
        Rule(
            bitColon | bitEquals,
            #"(?i)((?:access|refresh|id|session|auth)[_-]?token|(?:api|secret|private|access)[_-]?key|client[_-]?secret|password)(\\?["']?\s*+[:=]\s*+)(?:(\\")(?:[^"\\]|\\\\\\?.|\\[^"])++|(")(?:[^"\\]|\\.)++|(')(?:[^'\\]|\\.)++|[^"'\\,\s;}&]+)"#,
            "$1$2$3$4$5\(placeholder)"),
        // Secrets in URL query parameters: `?token=…`, `&code=…`. The value ends the match.
        Rule(
            bitEquals,
            #"(?i)([?&](?:token|key|code|secret|signature|access_token)=)[^&\s#"']+"#,
            "$1\(placeholder)"),
        // Tokens and secrets assigned in prose: `token=…`, `refresh_secret=…`. Starts at a
        // fixed word that no letter or digit comes before; the value ends the match.
        Rule(bitEquals, #"(?i)(?<![A-Za-z0-9])(token|secret)=[^\s&"',;]+"#, "$1=\(placeholder)"),
        // Generic secret fields in JSON and in escaped JSON: `"key": "…"`, `\"token\":\"…\"`.
        // The value goes to its closing quote, which stays, or to the end of the text, with
        // escapes as in the labeled rule. An empty value stays empty. Starts at a fixed word;
        // the value is possessive and ends the match.
        Rule(
            bitColon,
            #"(?i)"(key|token|secret)"(\s*+:\s*+)"(?:[^"\\]|\\.)++"#,
            "\"$1\"$2\"\(placeholder)"),
        Rule(
            bitColon,
            #"(?i)\\"(key|token|secret)\\"(\s*+:\s*+)\\"(?:[^"\\]|\\\\\\?.|\\[^"])++"#,
            #"\\"$1\\"$2\\"\#(placeholder)"#),
        // UUIDs identify accounts and organizations. Fixed length.
        Rule(
            bitUUID, #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#
        ),
        // Email addresses. The local part starts only at the left edge of its run and is
        // possessive, so it goes completely, at any length; the domain has the bounds of
        // RFC 5321.
        Rule(
            bitEmail,
            #"(?<![A-Z0-9a-z._%+-])[A-Z0-9a-z._%+-]++@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,63}"#),
        // Home directories reveal the macOS user name. `/Users/Shared` is no user, and a
        // command shown on a card must keep a path in it. The name ends the match.
        Rule(bitUsers, #"/Users/(?!Shared(?![^/\s"']))[^/\s"']+"#, "/Users/\(placeholder)"),
        // Identity lines printed by command-line tools. Starts only at a line start. The spaces
        // after the label never include a line break, so an empty value keeps the next line;
        // they are possessive, so a value of only spaces stays as it is.
        Rule(
            bitColon,
            #"(?mi)^(Session name|Organization|Cwd|Email|Session id):[ \t]*+.+$"#,
            "$1: \(placeholder)"),
    ]
}
