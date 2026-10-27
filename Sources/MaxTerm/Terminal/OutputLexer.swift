import Foundation
import AppKit

// Output syntax highlighting. Rules (keyword, permissions, option, operator, string, ip, mac, datetime,
// number) are applied to the text of a terminal row, TextMate-style: at each position the earliest match
// wins, ties go to the rule listed first. Colors come from the theme's scopes (AppTheme.color(forScope:)).
// ViewportHighlighter applies them to the visible rows of the parsed screen.

struct HighlightRule {
    let regex: NSRegularExpression
    let scope: String
    /// Per-capture-group scopes, as in the lexer's "captures".
    var captures: [Int: String] = [:]
    /// Permissions strings ("drwxr-xr-x") are colored per character.
    var perChar = false

    init(_ pattern: String, _ scope: String, captures: [Int: String] = [:], perChar: Bool = false) {
        regex = try! NSRegularExpression(pattern: pattern)
        self.scope = scope
        self.captures = captures
        self.perChar = perChar
    }
}

enum OutputLexer {
    static let rules: [HighlightRule] = [
        // keyword
        HighlightRule(#"(?i)\b(bad|cannot( \w++)?|denied|deprecated|disabled|errors?|fail(ed)?|failure|false|important|incorrect|invalid|no( \w++)?|none|((do|does|can|will|could|should|would) )?not( \w++)?|(do|does|ca|wo|could|should|would)n't(( be)? \w++)?|refused|unknown|unsupported|warn(ing)?|wrong)\b"#, "token.error-token"),
        HighlightRule(#"(?i)\b(can( \w++)?|correct(ly)?|known|ok|pass(ed)?|success(ful(ly)?)?|supported|true|yes|valid)\b"#, "token.success-token"),
        HighlightRule(#"(?i)\b(closed|exited|debug|disconnected|skipped|stopped|sudo|terminated)\b"#, "token.warn-token"),
        HighlightRule(#"(?i)\b(access|any|authentication|connection|disconnection|info|login|operation|password|permission)\b"#, "token.info-token"),
        // permissions
        HighlightRule(#"(?<=\s|^)[bcCdDlMnpPs?-](?:[rw-]{2}[xsStT-]){3}[.+@]?(?= )"#, "", perChar: true),
        // option
        HighlightRule(#"(?<=[\[|])(--?\w[-\w]*+)\b"#, "variable.language"),
        HighlightRule(#"(?<=\s)(?:--?)\w[-\w]*+(?:(=)(\w++))?\b"#, "variable.language",
                      captures: [1: "meta.diff", 2: "token.info-token"]),
        // operator
        HighlightRule(#"[=:;|?*$<>&+-]"#, "punctuation.definition.delimiter"),
        HighlightRule(#"[()\[\]{}]"#, "punctuation.definition.block"),
        // string (the lexer ends an unterminated string at the line end)
        HighlightRule(#"(['"])[^\r\n]*?(?:\1|(?=[\r\n])|$)"#, "string"),
        // ip: IPv4, full IPv6 and compressed IPv6 (the lexer's \g<X> subroutines spelled out)
        HighlightRule(#"\b(?:(?:[01]?\d\d?|2[0-4]\d|25[0-5])\.){3}(?:[01]?\d\d?|2[0-4]\d|25[0-5])\b"#, "markup.heading"),
        HighlightRule(#"(?i)(?<![\w:])(?:(?:[a-f0-9]{1,4}:){7}[a-f0-9]{1,4}|(?:[a-f0-9]{1,4}(?::[a-f0-9]{1,4}){0,6})?::(?:[a-f0-9]{1,4}(?::[a-f0-9]{1,4}){0,6})?)(?![\w:])"#, "markup.heading"),
        // mac
        HighlightRule(#"(?i)\b((([a-f0-9]{2}:){5}|([a-f0-9]{2}-){5})[a-f0-9]{2})\b"#, "markup.heading"),
        // datetime
        HighlightRule(#"\b\d{4}[/-]\d{1,2}[/-]\d{1,2}(?:[ T]\d{1,2}(?::\d{2}){1,2}(?:\.\d+)?Z?(?: (GMT))?)?\b"#, "markup.heading",
                      captures: [1: "token.warn-token"]),
        HighlightRule(#"\b\d{1,2}[/-]\d{1,2}[/-]\d{2}(?:\d{2})?\b"#, "markup.heading"),
        HighlightRule(#"\b\d{8}T\d{6}Z?\b"#, "markup.heading"),
        HighlightRule(#"\b\d{1,2}(?::\d{2}){1,2}(?:\.\d+)?(?: (?:(AM|GMT)|(PM)))?\b"#, "markup.heading",
                      captures: [1: "token.warn-token", 2: "token.info-token"]),
        HighlightRule(#"(?i)\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sept?|Oct|Nov|Dec)\b"#, "markup.heading"),
        HighlightRule(#"(?i)\b(Mon|Tues?|Wed|Thur?|Fri|Sat|Sun)\b"#, "markup.heading"),
        // number
        HighlightRule(#"(?<=\s)(0x[[:xdigit:]]++|([[:xdigit:]]{4}){1,2})\b"#, "constant.numeric"),
        HighlightRule(#"(?<!\w)(?<![_\d.])(?<!\S-)\d++(\.\d++)*+(e[+-]\d++)?%?(?![_-])(?=\b|\s)"#, "constant.numeric"),
    ]

    /// Per-character scopes for a permissions string (lexer "permissions" repository).
    static func permissionScope(_ c: Character, first: Bool) -> String {
        if first { return "bcdlp".contains(c) ? "token.debug-token" : "punctuation.definition.delimiter" }
        switch c {
        case "r": return "token.info-token"
        case "w": return "token.warn-token"
        case "x", "s", "S", "t", "T": return "token.error-token"
        default: return "punctuation.definition.delimiter"
        }
    }

    /// Scoped ranges (UTF-16) of the highlighted tokens in `text`, in order and not overlapping.
    static func spans(in text: String) -> [(range: NSRange, scope: String)] {
        let ns = text as NSString
        let length = ns.length
        var spans: [(range: NSRange, scope: String)] = []
        // Each rule scans the text once. Its next match at or after `pos` is the next one in that list, unless the
        // list's previous match runs past `pos` (it overlapped a token another rule took); only then is the rule
        // searched again from `pos`. That gives the same tokens as searching every rule from every position,
        // which cost one regex call per rule per token and made highlighting the bottleneck for fast output.
        let all = rules.map { $0.regex.matches(in: text, options: [.withoutAnchoringBounds], range: NSRange(location: 0, length: length)) }
        var idx = [Int](repeating: 0, count: rules.count)
        var resumed = [NSTextCheckingResult??](repeating: nil, count: rules.count)   // a search from inside a list match
        var next = [NSTextCheckingResult?](repeating: nil, count: rules.count)
        func search(_ i: Int, _ pos: Int) -> NSTextCheckingResult? {
            let m = rules[i].regex.firstMatch(in: text, options: [.withoutAnchoringBounds],
                                              range: NSRange(location: pos, length: length - pos))
            resumed[i] = .some(m)
            return m
        }
        func candidate(_ i: Int, _ pos: Int) -> NSTextCheckingResult? {
            if let r = resumed[i] {
                guard let m = r, m.range.location < pos else { return r }
                resumed[i] = nil
                if NSMaxRange(m.range) > pos { return search(i, pos) }
            }
            let list = all[i]
            while idx[i] < list.count, list[idx[i]].range.location < pos { idx[i] += 1 }
            if idx[i] > 0, NSMaxRange(list[idx[i] - 1].range) > pos { return search(i, pos) }
            return idx[i] < list.count ? list[idx[i]] : nil
        }
        var pos = 0
        while pos < length {
            var best: Int?
            for i in rules.indices {
                next[i] = candidate(i, pos)
                guard let m = next[i], m.range.length > 0 else { continue }
                if best == nil || m.range.location < next[best!]!.range.location { best = i }
            }
            guard let b = best, let m = next[b] else { break }
            let rule = rules[b]
            if rule.perChar {
                let token = ns.substring(with: m.range)
                for (k, ch) in token.enumerated() {
                    spans.append((NSRange(location: m.range.location + k, length: 1), permissionScope(ch, first: k == 0)))
                }
            } else {
                // Captured groups get their own scope; the rest of the match takes the rule's scope.
                var cursor = m.range.location
                let groups = rule.captures.keys.sorted().compactMap { g -> (NSRange, String)? in
                    let r = m.range(at: g)
                    return r.location == NSNotFound || r.length == 0 ? nil : (r, rule.captures[g]!)
                }.sorted { $0.0.location < $1.0.location }
                for (r, scope) in groups where r.location >= cursor {
                    if r.location > cursor { spans.append((NSRange(location: cursor, length: r.location - cursor), rule.scope)) }
                    spans.append((r, scope))
                    cursor = NSMaxRange(r)
                }
                if cursor < NSMaxRange(m.range) {
                    spans.append((NSRange(location: cursor, length: NSMaxRange(m.range) - cursor), rule.scope))
                }
            }
            pos = NSMaxRange(m.range)
        }
        return spans
    }

    /// UTF-8 of `text` with each highlighted token wrapped in `sgr(scope)` … ESC[39m; `sgr` returns nil for
    /// scopes without a color. Ranges are walked forward once, so this is linear in the text.
    static func colorize(_ text: String, sgr: (String) -> [UInt8]?) -> [UInt8] {
        let spans = spans(in: text)
        guard !spans.isEmpty else { return Array(text.utf8) }
        var out: [UInt8] = []
        out.reserveCapacity(text.utf8.count + spans.count * 24)
        let u16 = text.utf16
        var index = u16.startIndex, offset = 0
        func advance(to target: Int) -> String.Index {
            index = u16.index(index, offsetBy: target - offset); offset = target; return index
        }
        var last = index
        for (r, scope) in spans {
            let start = advance(to: r.location)
            out.append(contentsOf: text.utf8[last..<start])
            let end = advance(to: NSMaxRange(r))
            if let code = sgr(scope) {
                out.append(contentsOf: code)
                out.append(contentsOf: text.utf8[start..<end])
                out.append(contentsOf: reset)
            } else {
                out.append(contentsOf: text.utf8[start..<end])
            }
            last = end
        }
        out.append(contentsOf: text.utf8[last...])
        return out
    }

    static let reset = Array("\u{1b}[39m".utf8)

    /// ESC[38;2;r;g;bm for a color.
    static func sgr(for color: NSColor) -> [UInt8] {
        let c = color.usingColorSpace(.sRGB) ?? color
        return Array("\u{1b}[38;2;\(Int(c.redComponent * 255));\(Int(c.greenComponent * 255));\(Int(c.blueComponent * 255))m".utf8)
    }

    /// Returns `text` with SGR truecolor runs around highlighted tokens.
    static func colorize(_ text: String, color: (String) -> NSColor?) -> String {
        String(decoding: colorize(text, sgr: { color($0).map(sgr(for:)) }), as: UTF8.self)
    }
}
