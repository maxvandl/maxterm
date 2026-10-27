import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // Unbundled runs (swift run / .build) have no Info.plist icon; MaxTerm.app gets it from AppIcon.icns.
        if !Bundle.main.bundlePath.hasSuffix(".app"),
           let url = Bundle.module.url(forResource: "AppIcon", withExtension: "png") {
            NSApp.applicationIconImage = NSImage(contentsOf: url)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Function keys (F3) as SwiftUI key equivalents.
private func fkey(_ code: Int) -> KeyEquivalent { KeyEquivalent(Character(UnicodeScalar(code)!)) }

struct MaxTermApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = SessionStore()

    var body: some Scene {
        // Single window: sessions live in one store, so a second window would steal their terminal views.
        Window("MaxTerm", id: "main") {
            ContentView()
                .environmentObject(store)
                .onOpenURL { store.handle(url: $0) }
                .frame(minWidth: 900, minHeight: 520)
                .onAppear { if store.sessions.isEmpty { store.open(.local) } }
        }
        // Bare ⌥-letter chords are left alone: the shell needs them for Meta.
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Session") { store.open(.local) }.keyboardShortcut("t", modifiers: .command)
                Button("Open Session...") { store.gotoSession() }.keyboardShortcut("o", modifiers: [.command, .option])
                Divider()
                Button("Disconnect Session") { store.disconnectCurrent() }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Reconnect Session") { store.reconnectCurrent() }.keyboardShortcut("r", modifiers: [.command, .shift])
                Divider()
                Button("Import Configuration...") { store.importConfiguration() }
                Button("Export Configuration...") { store.exportConfiguration() }
                Divider()
                Button("Close View") { if let s = store.current { store.close(s) } }.keyboardShortcut("w", modifiers: .command)
            }
            CommandGroup(after: .pasteboard) {
                Button("Paste Selected Text") { store.pasteSelectedText() }.keyboardShortcut("x", modifiers: [.command, .shift])
            }
            CommandMenu("Search") {
                Button("Find...") { store.search.show() }.keyboardShortcut("f", modifiers: .command)
                Divider()
                Button("Find Next") { store.search.next() }.keyboardShortcut(fkey(NSF3FunctionKey), modifiers: [])
                Button("Find Previous") { store.search.previous() }.keyboardShortcut(fkey(NSF3FunctionKey), modifiers: .shift)
                Button("Find Next (⌘G)") { store.search.next() }.keyboardShortcut("g", modifiers: .command)
                Button("Find Previous (⇧⌘G)") { store.search.previous() }.keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Find Next Selection") { store.search.findSelection(forward: true) }
                    .keyboardShortcut(fkey(NSF3FunctionKey), modifiers: .command)
                Button("Find Previous Selection") { store.search.findSelection(forward: false) }
                    .keyboardShortcut(fkey(NSF3FunctionKey), modifiers: [.command, .shift])
            }
            CommandMenu("Goto") {
                Button("Goto Address Bar") { store.focusMode = false; store.focusAddressTick += 1 }
                    .keyboardShortcut("l", modifiers: .command)
                Button("Goto Session...") { store.gotoSession() }
                Divider()
                Button("Activate Next View") { store.cycle(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Activate Previous View") { store.cycle(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
                Divider()
                ForEach(1...9, id: \.self) { n in
                    Button("View \(n)") { store.select(index: n - 1) }
                        .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
                }
            }
            CommandGroup(before: .toolbar) {
                Button("Menu Bar") { store.showMenuBar.toggle() }
                Button("Status Bar") { store.showStatusBar.toggle() }
                Button("Session Pane") { store.leftPane = .session; store.showLeftDock.toggle() }
                    .keyboardShortcut("b", modifiers: .command)
                Button("Filer Pane") { store.showRightDock.toggle() }
                Divider()
                Button("Zoom In") { store.zoom(1) }.keyboardShortcut("=", modifiers: .command)
                Button("Zoom Out") { store.zoom(-1) }.keyboardShortcut("-", modifiers: .command)
                Divider()
            }
            CommandMenu("Mode") {
                Button("Focus Mode") { store.focusMode.toggle() }.keyboardShortcut(.return, modifiers: .option)
                Button("Syntax Highlight") { ThemeManager.shared.highlightOutput.toggle() }
                Button("GPU Rendering") { ThemeManager.shared.gpuRendering.toggle() }
                Button("Always On Top") { store.toggleAlwaysOnTop() }
                Divider()
                Button("Lock Screen") { store.lock() }.keyboardShortcut("l", modifiers: [.command, .option])
            }
        }
    }
}
