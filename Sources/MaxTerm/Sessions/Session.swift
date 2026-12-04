import Foundation
import AppKit
import Combine
import SwiftTerm

enum SessionKind: Hashable {
    case local
    /// A specific local shell from the Shell pane (/etc/shells).
    case shell(String)
    case ssh(SSHTarget)
    /// Two-panel SCP file manager tab for an SSH target.
    case scp(SSHTarget)
    /// Live CPU / memory charts for an SSH target.
    case monitor(SSHTarget)
}

final class Session: Identifiable, ObservableObject {
    let id = UUID()
    let kind: SessionKind
    @Published var title: String
    @Published var connected = true
    /// Bumped on reconnect so the terminal view is rebuilt and the process restarted.
    @Published var generation = 0
    @Published var cwd: String?
    @Published var size: (rows: Int, cols: Int) = (24, 80)
    weak var terminalView: PtyTerminalView?

    init(kind: SessionKind, name: String? = nil) {
        self.kind = kind
        switch kind {
        case .local: title = name ?? "Local"
        case .shell(let path): title = name ?? (path as NSString).lastPathComponent
        case .ssh(let t): title = name ?? t.host
        case .scp(let t): title = "SCP · " + (name ?? t.host)
        case .monitor(let t): title = "CPU · " + (name ?? t.host)
        }
    }

    /// The app's full environment (keeps SSH_AUTH_SOCK, PATH, locale…), which SwiftTerm's default drops,
    /// plus terminal identification.
    var environment: [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "MaxTerm"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        if case .shell(let path) = kind { env["SHELL"] = path } else { env["SHELL"] = "/bin/zsh" }
        return env.map { "\($0.key)=\($0.value)" }
    }

    var isLocal: Bool {
        switch kind { case .local, .shell: return true; case .ssh, .scp, .monitor: return false }
    }

    /// Edit > Copy Session Url.
    var url: String {
        switch kind {
        case .local, .shell: return "file://" + (cwd ?? NSHomeDirectory())
        case .ssh(let t), .scp(let t), .monitor(let t): return "ssh://\(t.destination)" + (t.port.map { ":\($0)" } ?? "")
        }
    }

    /// Without keepalives a connection that died silently (network change, sleep) leaves ssh waiting forever,
    /// so the tab looks frozen; with them ssh exits after about a minute and Enter reconnects.
    static let keepAlive = ["-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=4"]

    /// Executable and arguments used to start the session's pty process.
    var command: (path: String, args: [String]) {
        switch kind {
        case .local:
            return ("/bin/zsh", ["-l"])          // zsh login shell regardless of the environment's $SHELL
        case .shell(let path):
            return (path, ["-l"])
        case .ssh(let target):
            return ("/usr/bin/ssh", Self.keepAlive + target.sshArgs)
        case .scp, .monitor:
            return ("/usr/bin/true", [])          // never started: these tabs show their own views, not a terminal
        }
    }
}

/// Dock panes: Session, Shell and Active in the left dock, Filer in the right dock.
/// The left dock also has "Active": the open tabs with their connection state.
enum DockPane: String, CaseIterable { case session = "Session", shell = "Shell", active = "Active", filer = "Filer" }

@MainActor final class SessionStore: ObservableObject {
    @Published var sessions: [Session] = []
    @Published var selection: Session.ID? {
        // Also when the tab is already selected: clicking it is how the keyboard gets back from the sidebar filter.
        didSet { focusTerminal() }
    }
    @Published var hosts: [SSHHost] = SSHConfig.load()
    @Published var showLeftDock = true
    @Published var leftPane: DockPane = .session
    @Published var showRightDock = false
    /// Dock widths, dragged at the dock's inner edge (`DockResizer`) and kept in settings.json.
    @Published var leftDockWidth: CGFloat = DockResizer.clamp(Settings.shared.double(.leftDockWidth) ?? 290) {
        didSet { Settings.shared.set(.leftDockWidth, Double(leftDockWidth)) }
    }
    @Published var rightDockWidth: CGFloat = DockResizer.clamp(Settings.shared.double(.rightDockWidth) ?? 280) {
        didSet { Settings.shared.set(.rightDockWidth, Double(rightDockWidth)) }
    }
    @Published var showMenuBar = true
    @Published var showStatusBar = true
    /// Mode > Focus Mode (Alt+Enter): only the tab bar and the terminal stay visible.
    @Published var focusMode = false
    @Published var locked = false
    @Published var focusAddressTick = 0
    @Published var focusFilterTick = 0
    let library = SessionLibrary()
    let search = SearchModel()

    init() {
        search.store = self
        library.watchForChanges()                // pick up edits from `MaxTerm mcp` and other processes
    }

    var current: Session? { sessions.first { $0.id == selection } }

    /// Gives the selected tab's terminal the keyboard, which otherwise could stay with the sidebar filter or an
    /// SCP panel and the visible tab looks frozen. A new tab's view is created, and a background tab's terminal
    /// put back into the window, on the next layout pass, hence the short retries.
    func focusTerminal(attempt: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0 : 0.1)) { [weak self] in
            guard let self, !self.locked, let session = self.current else { return }
            if let v = session.terminalView, let w = v.window {
                if w.firstResponder !== v { w.makeFirstResponder(v) }
            } else if attempt < 10 {
                self.focusTerminal(attempt: attempt + 1)
            }
        }
    }

    /// Re-publishes each open session's `connected` flag so views listing sessions (status dots) refresh.
    private var connectionWatchers: [UUID: AnyCancellable] = [:]

    func open(_ kind: SessionKind, name: String? = nil) {
        guard !locked else { return }
        let session = Session(kind: kind, name: name)
        connectionWatchers[session.id] = session.$connected.dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
        sessions.append(session)
        selection = session.id
    }

    /// Status of the SSH terminal tabs open to `target`: nil when none is open, true when one is connected.
    func connectionStatus(for target: SSHTarget) -> Bool? {
        let tabs = sessions.filter { if case .ssh(let t) = $0.kind { return t == target } else { return false } }
        return tabs.isEmpty ? nil : tabs.contains(where: \.connected)
    }

    /// Opens a session from the address bar text.
    @discardableResult
    func connect(address: String) -> Bool {
        let text = address.trimmingCharacters(in: .whitespaces)
        if text.lowercased() == "local" { open(.local); return true }
        if text.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: text) { open(.shell(text)); return true }
        guard let target = SSHTarget.parse(text, aliases: Set(hosts.map(\.alias))) else { return false }
        open(.ssh(target))
        return true
    }

    /// `force` is for the shell exiting on its own, which must close its tab even while the screen is locked.
    func close(_ session: Session, force: Bool = false) {
        guard force || !locked, let idx = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        session.terminalView?.terminate()
        connectionWatchers[session.id] = nil
        sessions.remove(at: idx)
        if selection == session.id {
            selection = sessions.indices.contains(idx) ? sessions[idx].id : sessions.last?.id
        }
    }

    func disconnectCurrent() { if !locked { current?.terminalView?.terminate() } }

    func reconnectCurrent() {
        guard !locked, let s = current else { return }
        reconnect(s)
    }

    /// Starts a disconnected SSH tab again in place, keeping its output; Enter in the tab does the same.
    func reconnect(_ s: Session) {
        guard !locked, !s.connected else { return }
        s.connected = true
        if let view = s.terminalView { view.restartProcess() } else { s.generation += 1 }
    }

    func select(index: Int) {
        if sessions.indices.contains(index) { selection = sessions[index].id }
    }

    func cycle(_ delta: Int) {
        guard let cur = sessions.firstIndex(where: { $0.id == selection }), !sessions.isEmpty else { return }
        select(index: (cur + delta + sessions.count) % sessions.count)
    }

    func reloadHosts() { hosts = SSHConfig.load() }

    /// maxterm://open?session=<id>&kind=terminal|scp|monitor opens a saved session (used by the MCP
    /// open_session tool). Only saved sessions can be opened this way, never arbitrary hosts.
    func handle(url: URL) {
        guard url.scheme == "maxterm", url.host == "open",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = items.first(where: { $0.name == "session" })?.value.flatMap(UUID.init(uuidString:)) else { return }
        library.reload()
        guard let s = library.items.first(where: { $0.id == id }) else { return }
        switch items.first(where: { $0.name == "kind" })?.value {
        case "scp": open(.scp(s.target), name: s.name)
        case "monitor": open(.monitor(s.target), name: s.name)
        default: open(.ssh(s.target), name: s.name)
        }
        NSApp?.activate(ignoringOtherApps: true)        // nil when there is no app (tests)
    }

    func closeAll() { sessions.forEach { close($0) } }

    /// Shells listed in /etc/shells, shown in the Shell pane.
    static let shells: [String] = {
        let text = (try? String(contentsOfFile: "/etc/shells", encoding: .utf8)) ?? "/bin/zsh\n/bin/bash"
        return text.split(separator: "\n").map(String.init)
            .filter { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }
    }()
}
