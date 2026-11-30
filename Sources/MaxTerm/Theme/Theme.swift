import SwiftUI
import AppKit

// MARK: - Color parsing (Qt-style "#AARRGGBB", names, and "a, b" light/dark pairs)

enum ColorParse {
    private static let named: [String: NSColor] = [
        "white": .white, "black": .black, "gray": .gray, "grey": .gray, "orange": .orange,
        "red": .red, "green": .green, "blue": .blue, "yellow": .yellow, "cyan": .cyan,
        "magenta": .magenta, "transparent": .clear,
    ]

    static func parse(_ raw: String) -> NSColor? {
        let first = raw.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? raw
        if let c = named[first.lowercased()] { return c }
        guard first.hasPrefix("#") else { return nil }
        let hex = String(first.dropFirst())
        guard let v = UInt32(hex, radix: 16) else { return nil }
        func c(_ x: UInt32) -> CGFloat { CGFloat(x & 0xff) / 255 }
        switch hex.count {
        case 6: return NSColor(srgbRed: c(v >> 16), green: c(v >> 8), blue: c(v), alpha: 1)
        case 8: return NSColor(srgbRed: c(v >> 16), green: c(v >> 8), blue: c(v), alpha: c(v >> 24))
        case 3:
            func d(_ x: UInt32) -> CGFloat { CGFloat(x & 0xf) / 15 }
            return NSColor(srgbRed: d(v >> 8), green: d(v >> 4), blue: d(v), alpha: 1)
        default: return nil
        }
    }

    static func blend(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
        let x = a.usingColorSpace(.sRGB) ?? a, y = b.usingColorSpace(.sRGB) ?? b
        return NSColor(srgbRed: x.redComponent + (y.redComponent - x.redComponent) * t,
                       green: x.greenComponent + (y.greenComponent - x.greenComponent) * t,
                       blue: x.blueComponent + (y.blueComponent - x.blueComponent) * t, alpha: 1)
    }
}

// MARK: - Theme model

struct AppTheme: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var background: NSColor        // terminal background
    var chrome: NSColor            // tab bar / panels
    var tab: NSColor               // selected tab
    var foreground: NSColor
    var selection: NSColor
    var ansi: [NSColor]            // 16 entries
    var fontFamilies: [String]
    var fontSize: CGFloat = 13
    /// TextMate-style scope → foreground color, from scheme.theme "scopes" (used by output highlighting).
    var scopeColors: [String: NSColor] = [:]

    /// Color for `scope`, matching the longest configured prefix ("token.error-token.macos" → "token.error-token").
    /// Themes without scope colors use `defaultScopes`.
    func color(forScope scope: String) -> NSColor? {
        let table = scopeColors.isEmpty ? Self.defaultScopes : scopeColors
        var parts = scope.split(separator: ".").map(String.init)
        while !parts.isEmpty {
            if let c = table[parts.joined(separator: ".")] { return c }
            parts.removeLast()
        }
        return nil
    }

    /// Output-highlighting colors for themes that define none.
    static let defaultScopes: [String: NSColor] = [
        "token.error-token": "#f44747", "token.warn-token": "#cd9731", "token.info-token": "#6796e6",
        "token.success-token": "#4ec94e", "token.debug-token": "#b267e6", "markup.heading": "#a6e22e",
        "constant.numeric": "#ae81ff", "string": "#e6db74", "variable.language": "#fd971f",
        "punctuation.definition": "#a6e22e", "meta.diff": "#75715e",
    ].mapValues { ColorParse.parse($0)! }

    var muted: NSColor { ColorParse.blend(foreground, chrome, 0.55) }

    // The literal is typed on its own: inferring it through the closure timed out the type checker in CI.
    private static let defaultAnsiHex: [Int] = [
        0x073642, 0xdc322f, 0x859900, 0xb58900, 0x268bd2, 0xd33682, 0x2aa198, 0xeee8d5,
        0x586e75, 0xff5f5f, 0x87d75f, 0xffd75f, 0x5fafff, 0xff87d7, 0x5fd7d7, 0xfdf6e3,
    ]
    static let defaultAnsi: [NSColor] = defaultAnsiHex.map { NSColor(srgbRed: CGFloat($0 >> 16 & 0xff) / 255, green: CGFloat($0 >> 8 & 0xff) / 255,
                    blue: CGFloat($0 & 0xff) / 255, alpha: 1) }

    /// Built-in default: graphite chrome and terminal, light gray text.
    static let dark = AppTheme(
        name: "MaxTerm Dark",
        background: ColorParse.parse("#1c1c1c")!, chrome: ColorParse.parse("#1c1c1c")!,
        tab: ColorParse.parse("#2b2b2b")!, foreground: ColorParse.parse("#bbbbbb")!,
        selection: ColorParse.parse("#264f78")!, ansi: defaultAnsi, fontFamilies: ["Roboto Mono", "Fira Code"])

    static let teal = AppTheme(
        name: "MaxTerm Teal",
        background: ColorParse.parse("#0e2a35")!, chrome: ColorParse.parse("#0e2a35")!,
        tab: ColorParse.parse("#19353f")!, foreground: ColorParse.parse("#c8d1d4")!,
        selection: ColorParse.parse("#4d5f8fff")!, ansi: defaultAnsi, fontFamilies: ["Roboto Mono", "Fira Code"])
}

// MARK: - Theme folders
//
// A theme is a folder in ~/.maxterm/themes containing:
//   scheme.theme  JSON (with // comment lines): "styles" (text.default colors and fonts, terminal.ansi* colors,
//                 text.selection) and "scopes" (TextMate-style scope → color, used by output highlighting)
//   gui.theme     optional Qt-style stylesheet; the QWidget and selected QTabBar::tab backgrounds give the chrome

enum ThemeLoader {
    static func load(dir: URL) -> AppTheme? {
        guard let scheme = readJSON(dir.appendingPathComponent("scheme.theme")),
              let styles = scheme["styles"] as? [[String: Any]] else { return nil }

        var byName: [String: [String: Any]] = [:]
        for s in styles {
            if let n = s["name"] as? String, let st = s["style"] as? [String: Any] { byName[n] = st }
        }
        func color(_ name: String, _ key: String) -> NSColor? {
            (byName[name]?[key] as? String).flatMap(ColorParse.parse)
        }

        let bg = color("text.default", "background") ?? AppTheme.dark.background
        let fg = color("text.default", "foreground") ?? AppTheme.dark.foreground
        let names = ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White"]
        let ansiNames = names.map { "terminal.ansi\($0)" } + names.map { "terminal.ansiBright\($0)" }
        let ansi = zip(ansiNames, AppTheme.defaultAnsi).map { color($0, "foreground") ?? $1 }

        var chrome = bg
        var tab = ColorParse.blend(bg, fg, 0.08)
        if let gui = try? String(contentsOf: dir.appendingPathComponent("gui.theme"), encoding: .utf8) {
            if let c = firstCapture(#"(?m)^QWidget\s*\{[^}]*?background-color:\s*([^;]+);"#, in: gui)
                .flatMap(ColorParse.parse) { chrome = c }
            if let c = firstCapture(#"QTabBar::tab:selected\s*\{[^}]*?background-color:\s*([^;]+);"#, in: gui)
                .flatMap(ColorParse.parse) { tab = c }
        }

        let families = (byName["text.default"]?["fontFamilies"] as? String)?
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        let size = (byName["text.default"]?["fontSize"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 13

        var scopes: [String: NSColor] = [:]
        for entry in scheme["scopes"] as? [[String: Any]] ?? [] {
            guard let fg = ((entry["style"] as? [String: Any])?["foreground"] as? String).flatMap(ColorParse.parse) else { continue }
            let raw = (entry["scope"] as? [String]) ?? [(entry["scope"] as? String) ?? ""]
            // Entries may hold several selectors ("meta.diff, meta.diff.header"); exclusions ("x - y") are skipped.
            for sel in raw.flatMap({ $0.split(separator: ",") }).map({ $0.trimmingCharacters(in: .whitespaces) })
            where !sel.isEmpty && !sel.contains(" ") {
                scopes[sel] = fg
            }
        }

        return AppTheme(name: dir.lastPathComponent, background: bg, chrome: chrome, tab: tab,
                        foreground: fg, selection: color("text.selection", "background") ?? AppTheme.dark.selection,
                        ansi: ansi, fontFamilies: families, fontSize: size, scopeColors: scopes)
    }

    /// .theme files are JSON with `//` comment lines.
    private static func readJSON(_ url: URL) -> [String: Any]? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let cleaned = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        return (try? JSONSerialization.jsonObject(with: Data(cleaned.utf8))) as? [String: Any]
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r]).trimmingCharacters(in: .whitespaces)
    }

    /// Registers the .ttf/.otf/.ttc files in ~/.maxterm/fonts for this process, so themes can name them.
    static func registerFonts(in dir: URL = AppPaths.fonts) {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for url in files where ["ttf", "otf", "ttc"].contains(url.pathExtension.lowercased()) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// The built-in themes followed by every theme folder in `dir` (~/.maxterm/themes).
    static func loadAll(from dir: URL = AppPaths.themes) -> [AppTheme] {
        var result = [AppTheme.dark, AppTheme.teal]
        let subs = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for sub in subs.sorted(by: { $0.path < $1.path }) {
            if let t = load(dir: sub), !result.contains(where: { $0.name == t.name }) { result.append(t) }
        }
        return result
    }
}


// MARK: - Manager + static accessors used by views

final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    @Published var themes: [AppTheme] = { ThemeLoader.registerFonts(); return ThemeLoader.loadAll() }()
    @Published var current: AppTheme = .dark {
        didSet { Settings.shared.set(.theme, current.name) }
    }
    /// Starts at the theme's text.default fontSize until the user zooms.
    @Published var fontSize: CGFloat = {
        let v = Settings.shared.double(.fontSize) ?? 0; return v > 0 ? v : 0
    }() {
        didSet { Settings.shared.set(.fontSize, Double(fontSize)) }
    }

    /// Mode > Syntax Highlight: color pty output (see OutputLexer).
    @Published var highlightOutput: Bool = Settings.shared.bool(.highlightOutput) ?? true {
        didSet { Settings.shared.set(.highlightOutput, highlightOutput) }
    }

    private init() {
        if let saved = Settings.shared.string(.theme), let t = themes.first(where: { $0.name == saved }) { current = t }
        if fontSize == 0 { fontSize = current.fontSize }
    }

    /// Mode > GPU Rendering: draw terminals with Metal instead of CoreGraphics.
    @Published var gpuRendering: Bool = Settings.shared.bool(.gpuRendering) ?? true {
        didSet { Settings.shared.set(.gpuRendering, gpuRendering) }
    }

    /// Picks up themes, fonts and settings written by an import.
    func reload() {
        Settings.shared.reload()
        ThemeLoader.registerFonts()
        themes = ThemeLoader.loadAll()
        if let saved = Settings.shared.string(.theme), let t = themes.first(where: { $0.name == saved }) { current = t }
        if let v = Settings.shared.double(.fontSize), v > 0 { fontSize = v }
        if let v = Settings.shared.bool(.highlightOutput) { highlightOutput = v }
    }

    func terminalFont() -> NSFont {
        for family in current.fontFamilies {
            if let f = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: fontSize) { return f }
        }
        return NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }
}

/// Views read colors here and observe `ThemeManager.shared` to refresh on change.
enum Theme {
    static var t: AppTheme { ThemeManager.shared.current }
    static var bg: Color { Color(nsColor: t.chrome) }
    static var tab: Color { Color(nsColor: t.tab) }
    static var fg: Color { Color(nsColor: t.foreground) }
    static var muted: Color { Color(nsColor: t.muted) }
    static var accent: Color { Color(nsColor: .systemOrange) }
    // Borders and placeholders derive from fg/chrome so every theme follows; focus blue, error pink and the
    // checked-toggle tint are fixed accents.
    static var border: Color { Color(nsColor: ColorParse.blend(t.chrome, t.foreground, 0.25)) }
    static var placeholder: Color { border }
    static var hover: Color { Color(nsColor: ColorParse.blend(t.chrome, t.foreground, 0.1)) }
    static var isDark: Bool {
        let c = t.chrome.usingColorSpace(.sRGB) ?? t.chrome
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent < 0.5
    }
    static var focus: Color { Color(nsColor: ColorParse.parse("#007acc")!) }
    static var error: Color { Color(nsColor: ColorParse.parse("#ff1493")!) }
    static var switchOn: Color { Color(nsColor: ColorParse.parse("#30acacac")!) }
    /// UI font: Roboto Mono, then Fira Code, then the system monospaced font.
    private static let uiFamily: String? = {
        _ = ThemeManager.shared                       // registers ~/.maxterm/fonts first
        let available = Set(NSFontManager.shared.availableFontFamilies)
        return ["Roboto Mono", "Fira Code"].first(where: available.contains)
    }()
    static func font(_ size: CGFloat = 12) -> Font {
        uiFamily.map { .custom($0, size: size) } ?? .system(size: size, design: .monospaced)
    }
}

/// Keeps the native title strip (traffic lights, no title text) above the app's own menu bar.
struct WindowChrome: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            guard let w = window else { return }
            w.titleVisibility = .hidden
            w.tabbingMode = .disallowed
        }
    }
    @ObservedObject private var tm = ThemeManager.shared
    func makeNSView(context: Context) -> NSView { Anchor() }
    func updateNSView(_ nsView: NSView, context: Context) { nsView.window?.backgroundColor = tm.current.chrome }
}

/// Keeps a window's AppKit appearance in step with the theme, so sheets, alerts and menus stay readable.
struct ThemedWindow: NSViewRepresentable {
    @ObservedObject private var tm = ThemeManager.shared
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        let appearance = NSAppearance(named: Theme.isDark ? .darkAqua : .aqua)
        DispatchQueue.main.async { nsView.window?.appearance = appearance }
    }
}

/// Progress of the running scp: current file, its percentage, rate and ETA, plus the overall bar.
struct TransferBar: View {
    @ObservedObject var transfer: ScpTransfer

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text(transfer.title).foregroundStyle(Theme.fg).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let overall = transfer.overall {
                    Text("\(Int(overall * 100))%  ·  \(size(transfer.doneBytes + transfer.currentBytes)) of \(size(transfer.totalBytes!))")
                        .foregroundStyle(Theme.muted)
                }
                Button("Cancel") { transfer.cancel() }.buttonStyle(.plain).foregroundStyle(Theme.error)
            }
            bar(transfer.overall ?? Double(transfer.filePercent) / 100, color: Theme.focus)
            HStack(spacing: 10) {
                Text(transfer.file.isEmpty ? "Connecting…" : transfer.file)
                    .foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                Spacer()
                if !transfer.file.isEmpty {
                    Text("\(transfer.filePercent)%").foregroundStyle(Theme.fg)
                    if !transfer.rate.isEmpty { Text(transfer.rate).foregroundStyle(Theme.muted) }
                    if !transfer.eta.isEmpty { Text("ETA " + transfer.eta).foregroundStyle(Theme.muted) }
                    Text("\(transfer.filesDone) done").foregroundStyle(Theme.muted)
                }
            }
            if transfer.overall != nil { bar(Double(transfer.filePercent) / 100, color: Theme.muted) }
        }
        .font(Theme.font(11))
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func bar(_ value: Double, color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.hover)
                Rectangle().fill(color).frame(width: geo.size.width * max(0, min(1, value)))
            }
        }
        .frame(height: 4)
        .animation(.linear(duration: 0.2), value: value)
    }

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary) }
}
