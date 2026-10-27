import SwiftUI
import AppKit
import LocalAuthentication
import SwiftTerm
import UniformTypeIdentifiers

/// Engines for Search > Search Online ({q} is the selected text).
let searchEngines: [(name: String, url: String)] = [
    ("Google", "https://google.com/search?q={q}"),
    ("Bing", "https://bing.com/search?q={q}"),
    ("Github", "https://github.com/search?q={q}"),
    ("Stackoverflow", "https://stackoverflow.com/search?q={q}"),
]

/// Actions used by the in-window menu bar and the macOS menu.
extension SessionStore {
    /// The terminal of the current tab, or nil while the screen is locked, so menu actions (copy, paste,
    /// save selection, search online) can't reach session content from under the lock.
    private var view: PtyTerminalView? { locked ? nil : current?.terminalView }

    func copyText() { if let v = view { v.copy(v) } }
    func pasteText() { if let v = view { v.paste(v) } }
    func pasteSelectedText() { if let s = view?.getSelection(), !s.isEmpty { view?.send(txt: s) } }
    func selectAllText() { view?.selectAll() }

    func copyToPasteboard(_ text: String) {
        guard !locked else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func saveSelectionAs() {
        guard let text = view?.getSelection(), !text.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "selection.txt"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url { try? text.write(to: url, atomically: true, encoding: .utf8) }
    }

    // MARK: Configuration import / export

    func exportConfiguration() {
        guard !locked else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MaxTerm-config-\(DateFormatter.backupStamp.string(from: Date()).prefix(8)).json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AppPaths.writePrivate(ConfigTransfer.export(library: library), to: url)
        } catch {
            alert("Export failed", error.localizedDescription)
        }
    }

    func importConfiguration() {
        guard !locked else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bundle = try ConfigTransfer.decode(Data(contentsOf: url))
            let ask = NSAlert()
            ask.messageText = "Import \(bundle.sessions.count) sessions, \(bundle.groups.count) empty groups and \(bundle.files.count) theme and font files?"
            ask.informativeText = """
            Merge adds the sessions and updates ones with the same name in the same group. \
            Replace makes them your only sessions. The current configuration is copied to \
            \(AppPaths.home.appendingPathComponent("backups").path) first.
            """
            ask.addButton(withTitle: "Merge")
            ask.addButton(withTitle: "Replace")
            ask.addButton(withTitle: "Cancel")
            let mode: ConfigTransfer.Mode
            switch ask.runModal() {
            case .alertFirstButtonReturn: mode = .merge
            case .alertSecondButtonReturn: mode = .replace
            default: return
            }
            let summary = try ConfigTransfer.apply(bundle, mode: mode, library: library)
            ThemeManager.shared.reload()
            alert("Configuration imported", summary.text)
        } catch {
            alert("Import failed", error.localizedDescription)
        }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    func searchOnline(_ template: String) {
        guard let q = view?.getSelection(), !q.isEmpty,
              let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: template.replacingOccurrences(of: "{q}", with: enc)) else { return }
        NSWorkspace.shared.open(url)
    }

    func zoom(_ delta: CGFloat) {
        let tm = ThemeManager.shared
        tm.fontSize = min(32, max(8, tm.fontSize + delta))
    }

    func scrollPage(_ dir: Int) {
        guard let v = view else { return }
        let rows = current?.size.rows ?? 24
        dir < 0 ? v.scrollUp(lines: rows) : v.scrollDown(lines: rows)
    }

    func toggleFullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }

    func toggleAlwaysOnTop() {
        guard let w = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible) else { return }
        w.level = w.level == .floating ? .normal : .floating
        objectWillChange.send()
    }
    var alwaysOnTop: Bool { (NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible))?.level == .floating }

    func gotoSession() { showLeftDock = true; leftPane = .session; focusMode = false; focusFilterTick += 1 }

    /// Mode > Lock Screen: hides the window content and blocks keyboard input to it (see LockKeyMonitor)
    /// until the macOS account owner authenticates. Refused when the Mac has no password or Touch ID,
    /// since such a lock could not be protected.
    func lock() {
        guard !locked else { return }
        var error: NSError?
        guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            let alert = NSAlert()
            alert.messageText = "Lock Screen needs a login password or Touch ID"
            alert.informativeText = error?.localizedDescription ?? ""
            alert.runModal()
            return
        }
        search.visible = false
        focusMode = false
        for w in NSApp.windows { w.makeFirstResponder(nil) }    // the terminal must not keep keyboard focus
        locked = true
    }

    func unlock() {
        let ctx = LAContext()
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "unlock MaxTerm") { ok, _ in
            guard ok else { return }
            DispatchQueue.main.async {
                self.locked = false
                if let v = self.current?.terminalView { v.window?.makeFirstResponder(v) }
            }
        }
    }

    // MARK: Menus (in-window menu bar); only implemented actions are listed.

    var openRecentItems: [MItem] {
        var items: [MItem] = [.item("Local Shell") { self.open(.local) }]
        if !library.items.isEmpty { items.append(.sep) }
        items += library.items.map { s in .item(s.name) { self.open(.ssh(s.target), name: s.name) } }
        if !hosts.isEmpty { items.append(.sep) }
        items += hosts.map { h in .item(h.alias) { self.open(.ssh(h.target)) } }
        return items
    }

    var kitMoreItems: [MItem] {
        let has = current != nil
        return [
            .item("Copy", "⌘C", enabled: has, copyText),
            .item("Paste", "⌘V", enabled: has, pasteText),
            .item("Paste Selected Text", "⇧⌘X", enabled: has, pasteSelectedText),
            .sep,
            .item("Save Selection As...", enabled: has, saveSelectionAs),
            .sep,
            .item("Zoom In", "⌘=") { self.zoom(1) },
            .item("Zoom Out", "⌘-") { self.zoom(-1) },
        ]
    }

    var menus: [(String, () -> [MItem])] {
        let has = current != nil
        let canReconnect = current.map { !$0.connected } ?? false
        return [
            ("Session", { [
                .item("New Session", "⌘T") { self.open(.local) },
                .sep,
                .item("Disconnect Session", "⇧⌘D", enabled: has, self.disconnectCurrent),
                .item("Reconnect Session", "⇧⌘R", enabled: canReconnect, self.reconnectCurrent),
                .sep,
                .item("Open Session...", "⌥⌘O", self.gotoSession),
                .sub("Open Recent", self.openRecentItems),
                .sep,
                .item("Save Selection As...", enabled: has, self.saveSelectionAs),
                .sep,
                .item("Import Configuration...", "", self.importConfiguration),
                .item("Export Configuration...", "", self.exportConfiguration),
                .sep,
                .item("Close View", "⌘W", enabled: has) { if let s = self.current { self.close(s) } },
                .item("Close All Views", enabled: has, self.closeAll),
                .item("Close Window") { NSApp.keyWindow?.performClose(nil) },
                .sep,
                .item("Exit", "⌘Q") { NSApp.terminate(nil) },
            ] }),
            ("Edit", { [
                .item("Copy", "⌘C", enabled: has, self.copyText),
                .item("Paste", "⌘V", enabled: has, self.pasteText),
                .item("Paste Selected Text", "⇧⌘X", enabled: has, self.pasteSelectedText),
                .sep,
                .item("Copy Session Name", enabled: has) { self.copyToPasteboard(self.current?.title ?? "") },
                .item("Copy Session Url", enabled: has) { self.copyToPasteboard(self.current?.url ?? "") },
            ] }),
            ("Search", { [
                .item("Find...", "⌃F", enabled: has) { self.search.show() },
                .sub("Search Online", searchEngines.map { e in .item(e.name, enabled: has) { self.searchOnline(e.url) } }),
                .sep,
                .item("Find Next", "F3", enabled: has) { self.search.next() },
                .item("Find Previous", "⇧F3", enabled: has) { self.search.previous() },
                .item("Find Next Selection", "⌘F3", enabled: has) { self.search.findSelection(forward: true) },
                .item("Find Previous Selection", "⇧⌘F3", enabled: has) { self.search.findSelection(forward: false) },
            ] }),
            ("Selection", { [
                .sub("Select", [.item("All", "⌘A", enabled: has, self.selectAllText)]),
            ] }),
            ("Goto", { [
                .item("Goto Address Bar", "⌘L") { self.focusMode = false; self.focusAddressTick += 1 },
                .item("Goto Session...", "⌥⌘O", self.gotoSession),
                .sep,
                .sub("Page", [
                    .item("Previous Page", enabled: has) { self.scrollPage(-1) },
                    .item("Next Page", enabled: has) { self.scrollPage(1) },
                ]),
            ] }),
            ("View", { [
                .sub("Bars", [
                    .item("Menu Bar", checked: self.showMenuBar) { self.showMenuBar.toggle() },
                    .item("Status Bar", checked: self.showStatusBar) { self.showStatusBar.toggle() },
                ]),
                .sub("Panes", [
                    .item("Session", checked: self.showLeftDock && self.leftPane == .session) {
                        self.leftPane = .session; self.showLeftDock = true },
                    .item("Shell", checked: self.showLeftDock && self.leftPane == .shell) {
                        self.leftPane = .shell; self.showLeftDock = true },
                    .item("Active Sessions", checked: self.showLeftDock && self.leftPane == .active) {
                        self.leftPane = .active; self.showLeftDock = true },
                    .item("Filer", checked: self.showRightDock) { self.showRightDock.toggle() },
                ]),
                .sep,
                .item("Zoom In", "⌘=") { self.zoom(1) },
                .item("Zoom Out", "⌘-") { self.zoom(-1) },
            ] }),
            ("Mode", { [
                .item("Focus Mode", "⌥↩", checked: self.focusMode) { self.focusMode.toggle() },
                .sep,
                .item("Full Screen", "⌃⌘F", self.toggleFullScreen),
                .item("Syntax Highlight", checked: ThemeManager.shared.highlightOutput) {
                    ThemeManager.shared.highlightOutput.toggle()
                },
                .item("GPU Rendering", checked: ThemeManager.shared.gpuRendering) {
                    ThemeManager.shared.gpuRendering.toggle()
                },
                .item("Always On Top", checked: self.alwaysOnTop, self.toggleAlwaysOnTop),
                .sep,
                .item("Lock Screen", "⌥⌘L") { self.lock() },
            ] }),
            ("Tool", { [
                .disabled("Sync Input..."),
                .sep,
                .disabled("Triggers..."),
                .disabled("Tunnels..."),
            ] }),
            ("Window", { [
                .item("Activate Next View", "⇧⌘]", enabled: self.sessions.count > 1) { self.cycle(1) },
                .item("Activate Previous View", "⇧⌘[", enabled: self.sessions.count > 1) { self.cycle(-1) },
                .sep,
            ] + self.sessions.enumerated().map { i, s in
                .item("\(i + 1) \(s.title)", checked: s.id == self.selection) { self.selection = s.id }
            } }),
            ("Help", { [
                .item("About MaxTerm") { NSApp.orderFrontStandardAboutPanel(nil) },
            ] }),
        ]
    }
}
