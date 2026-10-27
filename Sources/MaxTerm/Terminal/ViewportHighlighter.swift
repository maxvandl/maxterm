import AppKit
import SwiftTerm

/// Output highlighting as a layer over the parsed screen, as WindTerm does it: pty bytes go to the emulator
/// unchanged, and only rows that are on screen and changed since the last pass are tokenized (OutputLexer) and
/// recolored. Work per pass is bounded by the window height, so a flood of output (cat of a large log) runs at
/// the emulator's speed instead of being regex-matched byte by byte.
///
/// Only plain text is recolored: cells with the default foreground and background. Colors a program sets
/// itself are kept, and the alternate screen (vim, top…) is left alone. Recolored cells remember their
/// original attribute, so a row that changes (a prompt being edited) is restored before it is tokenized again.
final class ViewportHighlighter {
    var enabled = true {
        didSet { if enabled != oldValue { invalidate() } }
    }
    var color: (String) -> NSColor? = { _ in nil } {
        didSet { attributes.removeAll(); invalidate() }
    }

    private struct Recolored { let col: Int; let original: Attribute; let applied: Attribute }
    private final class RowState {
        weak var line: BufferLine?
        var generation: UInt64 = 0
        var cells: [Recolored] = []
    }
    private var rows: [ObjectIdentifier: RowState] = [:]
    /// Attribute for (style bits, scope); nil when the theme has no color for the scope.
    private var attributes: [Int: Attribute?] = [:]
    private var scopeIDs: [String: Int] = [:]
    private var forceAll = true
    private let factory = AttributeFactory()

    /// Next pass re-tokenizes every visible row (theme or toggle changed).
    func invalidate() { forceAll = true }

    /// Tokenizes the visible rows of `terminal` that changed. Takes the terminal lock; the caller must not hold it.
    /// Returns whether any cell changed, so the caller can ask for a redraw.
    @discardableResult
    func pass(_ terminal: Terminal) -> Bool {
        terminal.terminalLock.withLock {
            var changed = false
            var seen = Set<ObjectIdentifier>()
            let active = enabled && !terminal.isCurrentBufferAlternate
            for row in 0..<terminal.rows {
                guard let line = terminal.getLine(row: row) else { continue }
                let id = ObjectIdentifier(line)
                seen.insert(id)
                let state: RowState
                if let s = rows[id], s.line === line {
                    if !forceAll && s.generation == line.generation { continue }
                    state = s
                } else {
                    state = RowState(); state.line = line; rows[id] = state
                }
                changed = restore(state, in: line) || changed
                if active { changed = colorize(state, line: line, terminal: terminal) || changed }
                state.generation = line.generation
            }
            forceAll = false
            // Rows that left the screen keep their colors (scrollback); only their bookkeeping is dropped.
            if rows.count > seen.count { rows = rows.filter { seen.contains($0.key) } }
            return changed
        }
    }

    /// Puts back the attributes this highlighter replaced, where the program has not rewritten the cell since.
    private func restore(_ state: RowState, in line: BufferLine) -> Bool {
        guard !state.cells.isEmpty else { return false }
        for c in state.cells where c.col < line.count {
            var cell = line[c.col]
            if cell.attribute == c.applied { cell.attribute = c.original; line[c.col] = cell }
        }
        state.cells.removeAll(keepingCapacity: true)
        return true
    }

    private func colorize(_ state: RowState, line: BufferLine, terminal: Terminal) -> Bool {
        // Row text with the column of every UTF-16 unit, so lexer ranges map back to cells.
        var text = ""
        var columns: [Int] = []
        var plain: [Bool] = []
        let count = min(line.count, terminal.cols)
        text.reserveCapacity(count); columns.reserveCapacity(count); plain.reserveCapacity(count)
        for col in 0..<count {
            let cell = line[col]
            plain.append(Self.isPlain(cell.attribute))
            if cell.width == 0 { continue }                       // second half of a wide character
            var ch = cell.getCharacter()
            if ch == "\u{0}" { ch = " " }
            text.append(ch)
            for _ in 0..<String(ch).utf16.count { columns.append(col) }
        }
        guard plain.contains(true), text.contains(where: { $0 != " " }) else { return false }

        var applied = false
        for span in OutputLexer.spans(in: text) {
            let start = span.range.location, end = NSMaxRange(span.range)
            guard start < columns.count, end <= columns.count, end > start else { continue }
            let firstCol = columns[start]
            let lastCol = end < columns.count ? columns[end] - 1 : count - 1
            guard firstCol <= lastCol else { continue }
            for col in firstCol...lastCol where plain[col] {
                var cell = line[col]
                guard let attr = attribute(for: span.scope, style: cell.attribute.style) else { break }
                state.cells.append(Recolored(col: col, original: cell.attribute, applied: attr))
                cell.attribute = attr
                line[col] = cell
                applied = true
            }
        }
        return applied
    }

    /// Default foreground and background, no underline color: text the program left uncolored.
    private static func isPlain(_ a: Attribute) -> Bool {
        a.fg == .defaultColor && (a.bg == .defaultColor || a.bg == .defaultInvertedColor) && a.underlineColor == nil
    }

    private func attribute(for scope: String, style: CharacterStyle) -> Attribute? {
        let sid: Int
        if let s = scopeIDs[scope] { sid = s } else { sid = scopeIDs.count; scopeIDs[scope] = sid }
        let key = sid << 8 | Int(style.rawValue)
        if let cached = attributes[key] { return cached }
        let made = color(scope).flatMap { factory.make(color: $0, style: style) }
        attributes[key] = made
        return made
    }
}

/// SwiftTerm has no public initializer for `Attribute`, so attributes are made the way the emulator makes
/// them: by parsing an SGR sequence in a private terminal and reading back the cell it wrote.
private final class AttributeFactory: TerminalDelegate {
    private lazy var terminal = Terminal(delegate: self, options: TerminalOptions(cols: 4, rows: 1))

    func make(color: NSColor, style: CharacterStyle) -> Attribute? {
        let c = color.usingColorSpace(.sRGB) ?? color
        var params = ["0"]
        let bits: [(CharacterStyle, String)] = [(.bold, "1"), (.dim, "2"), (.italic, "3"), (.underline, "4"),
                                                (.blink, "5"), (.inverse, "7"), (.invisible, "8"), (.crossedOut, "9")]
        for (bit, code) in bits where style.contains(bit) { params.append(code) }
        params.append("38;2;\(Int(c.redComponent * 255));\(Int(c.greenComponent * 255));\(Int(c.blueComponent * 255))")
        return terminal.terminalLock.withLock {
            terminal.feed(text: "\u{1b}[H\u{1b}[\(params.joined(separator: ";"))mX\u{1b}[0m")
            return terminal.getCharData(col: 0, row: 0)?.attribute
        }
    }

    func send(source: Terminal, data: ArraySlice<UInt8>) {}
}
