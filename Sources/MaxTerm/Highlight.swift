import Foundation
import AppKit
import SwiftTerm

// Output syntax highlighting modeled on WindTerm's terminal/schemes/macos/macos.lexer.
// The lexer's top-level rules (keyword, permissions, option, operator, string, ip, mac, datetime, number)
// are applied to plain text in the pty stream, TextMate-style: at each position the earliest match wins,
// ties go to the rule listed first. Colors come from the theme's scheme.theme "scopes".
// Text is left alone while a program sets its own foreground color or uses the alternate screen (vim, top…).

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

enum WindLexer {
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

    /// Returns `text` with SGR truecolor runs around highlighted tokens.
    static func colorize(_ text: String, color: (String) -> NSColor?) -> String {
        let ns = text as NSString
        let length = ns.length
        var spans: [(range: NSRange, scope: String)] = []
        var next = [NSTextCheckingResult?](repeating: nil, count: rules.count)
        var searched = [Int](repeating: -1, count: rules.count)   // position each cached match was searched from
        var pos = 0
        while pos < length {
            var best: Int?
            for (i, rule) in rules.enumerated() {
                if searched[i] < 0 || (next[i].map { $0.range.location < pos } ?? false) {
                    next[i] = rule.regex.firstMatch(in: text, options: [.withoutAnchoringBounds],
                                                    range: NSRange(location: pos, length: length - pos))
                    searched[i] = pos
                }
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
        guard !spans.isEmpty else { return text }
        var out = ""
        var last = 0
        for (r, scope) in spans {
            if r.location > last { out += ns.substring(with: NSRange(location: last, length: r.location - last)) }
            let piece = ns.substring(with: r)
            if let c = color(scope)?.usingColorSpace(.sRGB) {
                out += "\u{1b}[38;2;\(Int(c.redComponent * 255));\(Int(c.greenComponent * 255));\(Int(c.blueComponent * 255))m"
                    + piece + "\u{1b}[39m"
            } else {
                out += piece
            }
            last = NSMaxRange(r)
        }
        if last < length { out += ns.substring(from: last) }
        return out
    }
}

/// Stream filter between the pty and the terminal emulator.
final class OutputHighlighter {
    var enabled = true
    var color: (String) -> NSColor? = { _ in nil }

    private var alternateScreen = false
    private var defaultForeground = true
    private var pending: [UInt8] = []           // incomplete escape sequence or UTF-8 tail from the last chunk
    /// An unterminated OSC/DCS would otherwise be buffered forever, hiding all later output and growing memory.
    static let maxPending = 64 * 1024

    func process(_ input: ArraySlice<UInt8>) -> [UInt8] {
        let bytes = pending + input
        pending = []
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + 64)
        var text: [UInt8] = []
        var i = 0

        func flushText() {
            guard !text.isEmpty else { return }
            if enabled && !alternateScreen && defaultForeground, let s = String(bytes: text, encoding: .utf8) {
                out += Array(WindLexer.colorize(s, color: color).utf8)
            } else {
                out += text
            }
            text.removeAll(keepingCapacity: true)
        }

        while i < bytes.count {
            let b = bytes[i]
            if b == 0x1b {
                guard let end = Self.escapeEnd(bytes, from: i) else {
                    flushText()
                    if bytes.count - i > Self.maxPending { out += bytes[i...]; return out }   // give up, pass through
                    pending = Array(bytes[i...]); return out
                }
                flushText()
                let seq = bytes[i..<end]
                track(seq)
                out += seq
                i = end
            } else if b < 0x20 && b != 0x0a && b != 0x0d && b != 0x09 {
                flushText(); out.append(b); i += 1          // BEL, BS, etc. pass straight through
            } else {
                text.append(b); i += 1
            }
        }
        // Hold back a split UTF-8 character so it is decoded with the next chunk.
        let tail = Self.incompleteUTF8Tail(text)
        if tail > 0 { pending = Array(text.suffix(tail)); text.removeLast(tail) }
        flushText()
        return out
    }

    /// End index (exclusive) of the escape sequence at `start`, or nil when it is cut off.
    static func escapeEnd(_ b: [UInt8], from start: Int) -> Int? {
        guard start + 1 < b.count else { return nil }
        switch b[start + 1] {
        case UInt8(ascii: "["):                                   // CSI … final byte 0x40–0x7E
            var j = start + 2
            while j < b.count { if (0x40...0x7e).contains(b[j]) { return j + 1 }; j += 1 }
            return nil
        case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"):   // OSC/DCS/APC/PM … BEL or ST
            var j = start + 2
            while j < b.count {
                if b[j] == 0x07 { return j + 1 }
                if b[j] == 0x1b, j + 1 < b.count, b[j + 1] == UInt8(ascii: "\\") { return j + 2 }
                if b[j] == 0x1b, j + 1 == b.count { return nil }
                j += 1
            }
            return nil
        case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "#"):
            return start + 2 < b.count ? start + 3 : nil          // charset designation: ESC ( B
        default:
            return start + 2
        }
    }

    private func track(_ seq: ArraySlice<UInt8>) {
        guard seq.count >= 3, seq[seq.startIndex + 1] == UInt8(ascii: "[") else { return }
        let body = String(decoding: seq.dropFirst(2).dropLast(), as: UTF8.self)
        switch seq.last! {
        case UInt8(ascii: "m"):
            var params = body.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
            if params.isEmpty { params = [0] }
            var k = 0
            while k < params.count {
                switch params[k] {
                case 0, 39: defaultForeground = true
                case 30...37, 90...97: defaultForeground = false
                case 38:
                    defaultForeground = false
                    k += (k + 1 < params.count && params[k + 1] == 5) ? 2 : 4
                case 48: k += (k + 1 < params.count && params[k + 1] == 5) ? 2 : 4
                default: break
                }
                k += 1
            }
        case UInt8(ascii: "h"), UInt8(ascii: "l"):
            if ["?1049", "?1047", "?47"].contains(body) { alternateScreen = seq.last == UInt8(ascii: "h") }
        default: break
        }
    }

    /// Number of trailing bytes that start a UTF-8 character not yet complete.
    static func incompleteUTF8Tail(_ b: [UInt8]) -> Int {
        var k = 0
        while k < min(3, b.count) {
            let c = b[b.count - 1 - k]
            if c & 0xC0 == 0x80 { k += 1; continue }               // continuation byte
            let need = c >= 0xF0 ? 4 : c >= 0xE0 ? 3 : c >= 0xC0 ? 2 : 1
            return need > k + 1 ? k + 1 : 0
        }
        return 0
    }
}

/// Events a hosted terminal reports to its owner (the subset of LocalProcessTerminalViewDelegate we use).
@MainActor protocol WindTerminalViewDelegate: AnyObject {
    func sizeChanged(source: WindTerminalView, newCols: Int, newRows: Int)
    func setTerminalTitle(source: WindTerminalView, title: String)
    func hostCurrentDirectoryUpdate(source: WindTerminalView, directory: String?)
    func processTerminated(source: WindTerminalView, exitCode: Int32?)
}

/// A terminal view that owns its pty process and passes the output through `OutputHighlighter`.
/// SwiftTerm's LocalProcessTerminalView feeds process output straight to its renderer through an
/// internal adapter, so there is no hook there; this view uses the public LocalProcess + feed() instead.
final class WindTerminalView: TerminalView, TerminalViewDelegate, LocalProcessDelegate {
    let highlighter = OutputHighlighter()
    weak var processDelegate: WindTerminalViewDelegate?
    private(set) var process: LocalProcess!

    override init(frame: CGRect) {
        super.init(frame: frame)
        terminalDelegate = self
        process = LocalProcess(delegate: self, dispatchQueue: .main)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func startProcess(executable: String, args: [String], environment: [String]?, currentDirectory: String?) {
        process.startProcess(executable: executable, args: args, environment: environment, currentDirectory: currentDirectory)
    }

    func terminate() { process.terminate() }

    // MARK: LocalProcessDelegate (delivered on the main queue)

    func dataReceived(slice: ArraySlice<UInt8>) {
        let bytes = highlighter.process(slice)
        if !bytes.isEmpty { feed(byteArray: bytes[...]) }
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        processDelegate?.processTerminated(source: self, exitCode: exitCode)
    }

    func getWindowSize() -> winsize {
        let d = terminalDimensions
        return winsize(ws_row: UInt16(max(1, d.rows)), ws_col: UInt16(max(1, d.cols)), ws_xpixel: 0, ws_ypixel: 0)
    }

    // MARK: TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) { process.send(data: data) }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        var size = getWindowSize()
        _ = process.updateWindowSize(&size)
        processDelegate?.sizeChanged(source: self, newCols: newCols, newRows: newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        processDelegate?.setTerminalTitle(source: self, title: title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        processDelegate?.hostCurrentDirectoryUpdate(source: self, directory: directory)
    }

    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    /// OSC 52 write: programs (vim, tmux) may set the clipboard; capped so output can't flood it.
    func clipboardCopy(source: TerminalView, content: Data) {
        guard content.count <= 1 << 20, let text = String(data: content, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// OSC 52 read is refused: any remote host, or a file you `cat`, could otherwise silently read the clipboard.
    func clipboardRead(source: TerminalView) -> Data? { nil }

    /// Links in output (OSC 8 or detected URLs) open only for web and mail schemes; output controls the URL,
    /// so file:, custom app schemes and the like are ignored.
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = Self.safeLinkURL(link) else { return }
        NSWorkspace.shared.open(url)
    }

    static func safeLinkURL(_ link: String) -> URL? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }
}
