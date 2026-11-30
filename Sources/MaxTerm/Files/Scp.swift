import SwiftUI
import AppKit

/// Identifies a two-panel SCP tab: local files on the left, the session's remote files on the right.
struct ScpRequest: Codable, Hashable {
    var name: String
    var target: SSHTarget
}

// MARK: - File operations for one panel

extension FilerModel {
    func fullPath(_ name: String) -> String {
        let dir = path.isEmpty ? (target == nil ? NSHomeDirectory() : ".") : path
        return (dir as NSString).appendingPathComponent(name)
    }

    /// Copies `names` from this panel into `other`'s current directory. One side must be local.
    /// With `transfer`, scp runs in a pty and its progress is published there.
    func copy(_ names: [String], to other: FilerModel, transfer: ScpTransfer? = nil) async {
        guard !names.isEmpty else { return }
        let sources = names.map(fullPath)
        let destDir = other.path.isEmpty ? "." : other.path
        let args: [String]
        switch (target, other.target) {
        case (nil, let remote?):
            args = Self.sshBase + ["-r"] + remote.scpOptions + sources + ["\(remote.destination):\(destDir)/"]
        case (let remote?, nil):
            args = Self.sshBase + ["-r"] + remote.scpOptions + sources.map { "\(remote.destination):\($0)" } + [destDir + "/"]
        case (nil, nil):
            let dest = URL(fileURLWithPath: destDir)
            var failed: [String] = []
            for src in sources {
                do { try FileManager.default.copyItem(at: URL(fileURLWithPath: src),
                                                      to: dest.appendingPathComponent((src as NSString).lastPathComponent)) }
                catch { failed.append(error.localizedDescription) }
            }
            message = failed.first ?? "Copied \(names.count) item(s)"
            other.reload()
            return
        case (_?, _?):
            message = "Remote-to-remote copy is not supported"
            return
        }
        message = "Copying \(names.count) item(s)…"
        if let transfer {
            let upload = target == nil
            let total: Int64? = upload ? TransferSize.local(sources)
                : await TransferSize.remote(sources, target: target!)
            let title = (upload ? "Uploading " : "Downloading ") + (names.count == 1 ? names[0] : "\(names.count) items")
            let r = await transfer.run(args, title: title, totalBytes: total)
            switch r.code {
            case 0?: message = "Copied \(names.count) item(s)"
            case nil: message = "Transfer cancelled"
            default: message = r.output.isEmpty ? "scp failed" : r.output
            }
        } else {
            let r = await runProcess("/usr/bin/scp", args)
            message = r.code == 0 ? "Copied \(names.count) item(s)" : r.err.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        other.reload()
    }

    func makeDirectory(_ name: String) async {
        if let target {
            let r = await runProcess("/usr/bin/ssh", Self.sshBase + target.sshArgs + ["mkdir -p \(shellQuote(fullPath(name)))"])
            if r.code != 0 { message = r.err.trimmingCharacters(in: .whitespacesAndNewlines) }
        } else {
            do { try FileManager.default.createDirectory(atPath: fullPath(name), withIntermediateDirectories: true) }
            catch { message = error.localizedDescription }
        }
        reload()
    }

    /// Local items go to the Trash; remote items are removed with `rm -rf`.
    func delete(_ names: [String]) async {
        if let target {
            let r = await runProcess("/usr/bin/ssh", Self.sshBase + target.sshArgs
                                     + ["rm -rf -- " + names.map { shellQuote(fullPath($0)) }.joined(separator: " ")])
            message = r.code == 0 ? "Deleted \(names.count) item(s)" : r.err.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            for n in names {
                do { try FileManager.default.trashItem(at: URL(fileURLWithPath: fullPath(n)), resultingItemURL: nil) }
                catch { message = error.localizedDescription }
            }
        }
        reload()
    }

    func go(to newPath: String) {
        path = target == nil ? (newPath as NSString).expandingTildeInPath : newPath
        reload()
    }
}

// MARK: - Window

struct ScpView: View {
    let request: ScpRequest
    /// Only the visible tab's F5/F7/F8 shortcuts are live (hidden tabs stay mounted).
    var isVisibleTab = true
    @StateObject private var local = FilerModel()
    @StateObject private var remote = FilerModel()
    @StateObject private var transfer = ScpTransfer()
    @State private var localSel: Set<String> = []
    @State private var remoteSel: Set<String> = []
    /// Keyboard cursor per panel: the row that arrow keys move and Enter opens.
    @State private var localCursor: String?
    @State private var remoteCursor: String?
    @State private var activeRemote = true
    @State private var newFolder: String?
    @State private var confirmDelete = false
    @ObservedObject private var tm = ThemeManager.shared

    private var active: FilerModel { activeRemote ? remote : local }
    private var passive: FilerModel { activeRemote ? local : remote }
    private var selection: [String] { Array(activeRemote ? remoteSel : localSel).sorted() }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ScpPanel(title: "Local", model: local, selection: $localSel, cursor: $localCursor,
                         active: !activeRemote) { activeRemote = false }
                VLine()
                ScpPanel(title: request.name + "  ·  " + request.target.destination, model: remote,
                         selection: $remoteSel, cursor: $remoteCursor, active: activeRemote) { activeRemote = true }
            }
            HLine()
            if transfer.running { TransferBar(transfer: transfer); HLine() }
            HStack(spacing: 12) {
                button(activeRemote ? "F5 Copy ←" : "F5 Copy →", key: NSF5FunctionKey, enabled: !selection.isEmpty && !transfer.running) {
                    let names = selection
                    Task { await active.copy(names, to: passive, transfer: transfer) }
                }
                button("F7 New Folder", key: NSF7FunctionKey) { newFolder = "" }
                button("F8 Delete", key: NSF8FunctionKey, enabled: !selection.isEmpty) { confirmDelete = true }
                button("Refresh", key: nil) { local.reload(); remote.reload() }
                Spacer()
                Text(active.message ?? passive.message ?? "\(selection.count) selected")
                    .font(Theme.font(11)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 10).frame(height: 30)
        }
        .background(Theme.bg)
        .background(ScpKeyMonitor(enabled: isVisibleTab, handler: handleKey))
        .onAppear {
            local.configure(target: nil, path: NSHomeDirectory())
            remote.configure(target: request.target, path: "")
        }
        .alert("Delete \(selection.count) item(s)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                let names = selection
                if activeRemote { remoteSel = [] } else { localSel = [] }
                Task { await active.delete(names) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(activeRemote ? "Remote files are removed permanently." : "Local files are moved to the Trash.")
        }
        .alert("New Folder", isPresented: Binding(get: { newFolder != nil }, set: { if !$0 { newFolder = nil } })) {
            TextField("Name", text: Binding(get: { newFolder ?? "" }, set: { newFolder = $0 }))
            Button("Create") {
                if let name = newFolder, !name.isEmpty { Task { await active.makeDirectory(name) } }
                newFolder = nil
            }
            Button("Cancel", role: .cancel) { newFolder = nil }
        }
    }

    /// Keyboard navigation in the active panel; returns false for keys it does not handle.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard let key = ScpKey(event) else { return false }
        let model = active
        let names = [".."] + model.entries.map(\.name)
        var cursor = activeRemote ? remoteCursor : localCursor
        var selection = activeRemote ? remoteSel : localSel
        defer {
            if activeRemote { remoteCursor = cursor; remoteSel = selection } else { localCursor = cursor; localSel = selection }
        }
        switch key {
        case .switchPanel:
            activeRemote.toggle()
        case .move(let step, let extend):
            guard let next = ScpKey.target(in: names, from: cursor, step: step) else { return true }
            cursor = next
            if next == ".." { if !extend { selection = [] } }
            else if extend { selection.insert(next) } else { selection = [next] }
        case .toggle:
            guard let c = cursor, c != ".." else { return true }
            if selection.contains(c) { selection.remove(c) } else { selection.insert(c) }
        case .open:
            guard let c = cursor else { return true }
            selection = []; cursor = nil
            if c == ".." { model.up() } else if let e = model.entries.first(where: { $0.name == c }) { model.open(e) }
        case .up:
            selection = []; cursor = nil
            model.up()
        }
        return true
    }

    private func button(_ title: String, key: Int?, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        let b = Button(title, action: action).buttonStyle(.plain).font(Theme.font(12))
            .foregroundStyle(enabled ? Theme.fg : Theme.placeholder).disabled(!enabled)
        return Group {
            if let key, isVisibleTab { b.keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(key)!)), modifiers: []) } else { b }
        }
    }
}

struct ScpPanel: View {
    let title: String
    @ObservedObject var model: FilerModel
    @Binding var selection: Set<String>
    @Binding var cursor: String?
    let active: Bool
    let activate: () -> Void
    @State private var pathText = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(title).font(Theme.font(12)).foregroundStyle(Theme.fg).lineLimit(1).truncationMode(.middle)
                Spacer()
                if model.loading { ProgressView().controlSize(.small) }
                IconButton("arrow.up", size: 11) { selection = []; model.up() }.help("Parent folder")
                IconButton("arrow.clockwise", size: 11) { model.reload() }.help("Refresh")
            }
            .padding(.horizontal, 8).frame(height: 28)
            TextField("", text: $pathText).textFieldStyle(.plain).font(Theme.font(11)).foregroundStyle(Theme.fg)
                .padding(.horizontal, 6).frame(height: 22)
                .overlay(Rectangle().stroke(Theme.border))
                .padding(.horizontal, 8).padding(.bottom, 4)
                .onSubmit { selection = []; model.go(to: pathText) }
            HStack {
                Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                Text("Size").frame(width: 80, alignment: .trailing)
                Text("Modified").frame(width: 130, alignment: .leading).padding(.leading, 8)
            }
            .font(Theme.font(11)).foregroundStyle(Theme.muted).padding(.horizontal, 10).frame(height: 20)
            HLine()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        row(FileEntry(name: "..", isDir: true, size: 0, modified: "")).id("..")
                        ForEach(model.entries) { row($0).id($0.name) }
                    }
                }
                .onChange(of: cursor) { if let c = $0 { proxy.scrollTo(c) } }
            }
        }
        .overlay(Rectangle().stroke(active ? Theme.focus : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .simultaneousGesture(ClickGesture.make { _ in activate() })
        .onChange(of: model.path) { pathText = $0; cursor = nil }
    }

    private func row(_ e: FileEntry) -> some View {
        let isSel = selection.contains(e.name)
        return HStack {
            HStack(spacing: 6) {
                Image(systemName: e.isDir ? "folder.fill" : "doc").font(.system(size: 11))
                    .foregroundStyle(e.isDir ? Color(red: 0.36, green: 0.69, blue: 0.93) : Theme.muted).frame(width: 14)
                Text(e.name).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(e.isDir ? "" : ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file))
                .frame(width: 80, alignment: .trailing).foregroundStyle(Theme.muted)
            Text(e.modified).frame(width: 130, alignment: .leading).padding(.leading, 8).foregroundStyle(Theme.muted)
        }
        .font(Theme.font(12)).foregroundStyle(Theme.fg)
        .padding(.horizontal, 10).frame(height: 22)
        .background(isSel ? (active ? Theme.focus.opacity(0.45) : Theme.tab) : .clear)
        .overlay(Rectangle().stroke(active && cursor == e.name ? Theme.focus : .clear, lineWidth: 1).padding(1))
        .contentShape(Rectangle())
        .gesture(ClickGesture.make { clicks in
            activate()
            if clicks >= 2 {
                selection = []; cursor = nil
                if e.name == ".." { model.up() } else if e.isDir { model.enter(e) } else { model.open(e) }
                return
            }
            cursor = e.name
            guard e.name != ".." else { return }
            if NSEvent.modifierFlags.contains(.command) {
                if isSel { selection.remove(e.name) } else { selection.insert(e.name) }
            } else { selection = [e.name] }
        })
    }
}

/// A click that tolerates the few points a trackpad moves between press and release. SwiftUI's `TapGesture`
/// cancels on any movement, which lost clicks in the file lists. The handler gets the click count of the
/// mouse-up (1, then 2 for a double click), so a single click runs before the double click opens the row.
enum ClickGesture {
    static let slop: CGFloat = 8

    static func make(_ handler: @escaping (Int) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local).onEnded { g in
            guard isClick(g.translation) else { return }
            handler(NSApp.currentEvent?.clickCount ?? 1)
        }
    }

    static func isClick(_ translation: CGSize) -> Bool { hypot(translation.width, translation.height) <= slop }
}

/// A keyboard action in an SCP panel, decoded from a key press (Finder/WindTerm style).
enum ScpKey: Equatable {
    case move(step: Int, extend: Bool)   // ↑/↓ (⇧ extends the selection), Page Up/Down, Home/End
    case open                            // Return: enter a folder, open or download a file
    case up                              // Backspace: parent folder
    case toggle                          // Space: toggle the cursor row's selection
    case switchPanel                     // Tab

    static let page = 20

    init?(_ event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let shift = mods == .shift
        guard mods.isEmpty || shift || mods == .command else { return nil }
        switch event.keyCode {
        case 125: self = mods == .command ? .move(step: .max, extend: false) : .move(step: 1, extend: shift)      // ↓
        case 126: self = mods == .command ? .move(step: .min, extend: false) : .move(step: -1, extend: shift)     // ↑
        case 121 where mods.isEmpty: self = .move(step: Self.page, extend: false)                                 // Page Down
        case 116 where mods.isEmpty: self = .move(step: -Self.page, extend: false)                                // Page Up
        case 119 where mods.isEmpty: self = .move(step: .max, extend: false)                                       // End
        case 115 where mods.isEmpty: self = .move(step: .min, extend: false)                                       // Home
        case 36 where mods.isEmpty, 76 where mods.isEmpty: self = .open                                            // Return, Enter
        case 51 where mods.isEmpty: self = .up                                                                      // Backspace
        case 49 where mods.isEmpty: self = .toggle                                                                  // Space
        case 48 where mods.isEmpty: self = .switchPanel                                                             // Tab
        default: return nil
        }
    }

    /// The row `step` positions away from `current` (clamped to the list); the first row when there is no cursor yet.
    static func target(in names: [String], from current: String?, step: Int) -> String? {
        guard !names.isEmpty else { return nil }
        guard let current, let i = names.firstIndex(of: current) else { return step < 0 ? names.last : names.first }
        let j = step == .max ? names.count - 1 : step == .min ? 0 : i.addingReportingOverflow(step).partialValue
        return names[min(max(j, 0), names.count - 1)]
    }
}

/// Routes key presses to the SCP view while its tab is visible. A local monitor runs before any view, so no
/// first responder is needed; text fields (the path line) keep their keys because the monitor skips them.
struct ScpKeyMonitor: NSViewRepresentable {
    let enabled: Bool
    let handler: (NSEvent) -> Bool

    final class Coordinator {
        var monitor: Any?
        var enabled = false
        var handler: (NSEvent) -> Bool = { _ in false }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let c = context.coordinator
        c.enabled = enabled; c.handler = handler
        c.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard c.enabled, let window = view?.window, event.window === window,
                  !(window.firstResponder is NSTextView) else { return event }
            return c.handler(event) ? nil : event
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.enabled = enabled; context.coordinator.handler = handler
    }
}
