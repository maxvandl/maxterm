import SwiftUI
import AppKit
import SwiftTerm

// WindTerm's terminal search (Text.Find / FindNext / FindPrevious / Find*Selection in wind.actions):
// an incremental find field with Match Case, Match Whole Word and Use Regular Expression switches,
// a "%1 of %2" counter, a wrap indicator, and a deeppink border when nothing matches.
// Matching and selection are done by SwiftTerm; this file adds the counter and the bar.

enum SearchMatcher {
    /// Builds the regex SwiftTerm-equivalent options imply; nil for an empty or invalid pattern.
    static func regex(_ term: String, _ options: SearchOptions) -> NSRegularExpression? {
        guard !term.isEmpty else { return nil }
        var pattern = options.regex ? term : NSRegularExpression.escapedPattern(for: term)
        if options.wholeWord { pattern = #"(?<!\w)(?:"# + pattern + #")(?!\w)"# }
        return try? NSRegularExpression(pattern: pattern, options: options.caseSensitive ? [] : [.caseInsensitive])
    }

    /// Number of non-empty matches across `lines`.
    static func count(_ term: String, _ options: SearchOptions, in lines: [String]) -> Int {
        guard let re = regex(term, options) else { return 0 }
        return lines.reduce(0) { total, line in
            total + re.matches(in: line, range: NSRange(line.startIndex..., in: line)).filter { $0.range.length > 0 }.count
        }
    }

}

@MainActor final class SearchModel: ObservableObject {
    @Published var visible = false
    @Published var term = ""
    @Published var matchCase = false
    @Published var wholeWord = false
    @Published var useRegex = false
    @Published private(set) var total = 0
    @Published private(set) var index: Int?      // 0-based position of the selected match
    @Published private(set) var wrapped = false
    @Published var focusTick = 0

    weak var store: SessionStore?

    var options: SearchOptions { SearchOptions(caseSensitive: matchCase, regex: useRegex, wholeWord: wholeWord) }
    var invalidRegex: Bool { useRegex && !term.isEmpty && SearchMatcher.regex(term, options) == nil }
    var failed: Bool { !term.isEmpty && (invalidRegex || total == 0) }
    var status: String {
        guard !term.isEmpty else { return "" }
        if invalidRegex { return "Invalid regex" }
        if total == 0 { return "No results" }
        return index.map { "\($0 + 1) of \(total)" } ?? "\(total)"
    }

    private var view: WindTerminalView? { store?.current?.terminalView }

    func show() {
        if let sel = view?.getSelection(), !sel.isEmpty, !sel.contains("\n") { term = sel }
        visible = true
        focusTick += 1
        restart()
    }

    func hide() {
        visible = false
        view?.clearSearch()
        index = nil
        if let v = view { v.window?.makeFirstResponder(v) }
    }

    /// Incremental search: re-run from the top of the buffer whenever the term or a switch changes.
    func restart() {
        guard let view else { return }
        view.clearSearch()
        index = nil; wrapped = false
        recount(view)
        guard total > 0 else { return }
        if view.findNext(term, options: options) { index = 0 }
    }

    func next() { step(forward: true) }
    func previous() { step(forward: false) }

    /// Find Next/Previous Selection: search for the selected text (WindTerm's Ctrl+F3 / Ctrl+Shift+F3).
    func findSelection(forward: Bool) {
        guard let sel = view?.getSelection(), !sel.isEmpty else { return }
        term = sel; matchCase = false; wholeWord = false; useRegex = false
        restart()
        if !forward { step(forward: false) }
    }

    private func step(forward: Bool) {
        guard let view, !term.isEmpty else { show(); return }
        guard total > 0 else { index = nil; return }
        let found = forward ? view.findNext(term, options: options) : view.findPrevious(term, options: options)
        guard found else { index = nil; return }
        let old = index
        let new = old.map { (($0 + (forward ? 1 : -1)) % total + total) % total } ?? (forward ? 0 : total - 1)
        wrapped = old != nil && (forward ? new < old! : new > old!)
        index = new
    }

    /// SwiftTerm keeps its buffer internal, so the text comes from a select-all copy taken right after
    /// `clearSearch()` (search restarts from the top anyway). Counted once per term/option change.
    private func recount(_ view: WindTerminalView) {
        guard SearchMatcher.regex(term, options) != nil else { total = 0; return }
        view.selectAll()
        let text = view.getSelection() ?? ""
        view.selectNone()
        total = SearchMatcher.count(term, options, in: text.components(separatedBy: "\n"))
    }
}

/// ⌃F opens the find bar, as WindTerm's `<Meta+F>` → Text.Find (Qt's Meta is the Control key on macOS).
/// A local monitor runs before the terminal view, which would otherwise send ^F (forward-char) to the shell.
struct FindKeyMonitor: NSViewRepresentable {
    let action: () -> Void

    final class Coordinator {
        var monitor: Any?
        var action: () -> Void = {}
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let c = context.coordinator
        c.action = action
        c.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard Self.isControlF(event), event.window != nil, event.window === view?.window else { return event }
            c.action()
            return nil
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) { context.coordinator.action = action }

    static func isControlF(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            == .control && event.charactersIgnoringModifiers?.lowercased() == "f"
    }
}

/// Shows the bar while `model.visible`. It observes the model itself: ContentView only observes the
/// store, so a change to the nested model's `visible` would not redraw it (the close button did nothing).
struct SearchBarHost: View {
    @ObservedObject var model: SearchModel
    var body: some View {
        if model.visible { SearchBar(model: model) }
    }
}

// MARK: - Find bar (WindTerm SearchPane look: Qt line edit with switch buttons inside)

struct SearchBar: View {
    @ObservedObject var model: SearchModel
    @ObservedObject private var tm = ThemeManager.shared
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text("Find:").font(Theme.font(12)).foregroundStyle(Theme.fg)
            HStack(spacing: 2) {
                TextField("", text: $model.term, prompt: Text("Find").foregroundColor(Theme.placeholder))
                    .textFieldStyle(.plain).font(Theme.font(12)).foregroundStyle(Theme.fg)
                    .focused($focused)
                    .onSubmit { NSEvent.modifierFlags.contains(.shift) ? model.previous() : model.next() }
                    .onExitCommand { model.hide() }
                if model.wrapped {
                    Image(systemName: "arrow.uturn.down").font(.system(size: 10)).foregroundStyle(Theme.muted)
                        .help("Search wrapped")
                }
                Text(model.status).font(Theme.font(11))
                    .foregroundStyle(model.failed ? Theme.error : Theme.muted).lineLimit(1).fixedSize()
                SwitchButton(label: "Aa", help: "Match Case", on: $model.matchCase)
                SwitchButton(label: "ab", underline: true, help: "Match Whole Word", on: $model.wholeWord)
                SwitchButton(label: ".*", help: "Use Regular Expression", on: $model.useRegex)
            }
            .padding(.leading, 4).padding(.trailing, 2).frame(height: 24)
            .background(Theme.bg)
            .overlay(Rectangle().stroke(model.failed ? Theme.error : (focused ? Theme.focus : Theme.border)))
            .frame(maxWidth: 520)
            IconButton("chevron.up") { model.previous() }.help("Find Previous (⇧F3)")
            IconButton("chevron.down") { model.next() }.help("Find Next (F3)")
            Spacer(minLength: 0)
            IconButton("xmark") { model.hide() }.help("Close (Esc)")
        }
        .padding(.horizontal, 8).frame(height: 32)
        .background(Theme.bg)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
        .onAppear { focused = true }
        .onChange(of: model.focusTick) { _ in focused = true }
        .onChange(of: model.term) { _ in model.restart() }
        .onChange(of: model.matchCase) { _ in model.restart() }
        .onChange(of: model.wholeWord) { _ in model.restart() }
        .onChange(of: model.useRegex) { _ in model.restart() }
    }
}

/// Toggle inside a line edit; checked state matches gui.theme `QLineEdit > SwitchButton:checked`.
struct SwitchButton: View {
    let label: String
    var underline = false
    let help: String
    @Binding var on: Bool
    @State private var hover = false

    var body: some View {
        Button { on.toggle() } label: {
            Text(label).font(.system(size: 11, weight: .semibold, design: .monospaced)).underline(underline)
                .foregroundStyle(on ? Theme.fg : Theme.muted)
                .frame(width: 22, height: 18)
                .background(on ? Theme.switchOn : (hover ? Theme.switchOn.opacity(0.6) : .clear))
                .overlay(Rectangle().stroke(hover ? Theme.muted : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).onHover { hover = $0 }
    }
}
