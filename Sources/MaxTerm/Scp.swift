import SwiftUI
import AppKit

/// Opens a two-panel SCP window: local files on the left, the session's remote files on the right.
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
                ScpPanel(title: "Local", model: local, selection: $localSel, active: !activeRemote) { activeRemote = false }
                VLine()
                ScpPanel(title: request.name + "  ·  " + request.target.destination, model: remote,
                         selection: $remoteSel, active: activeRemote) { activeRemote = true }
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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    row(FileEntry(name: "..", isDir: true, size: 0, modified: ""))
                    ForEach(model.entries) { row($0) }
                }
            }
        }
        .overlay(Rectangle().stroke(active ? Theme.focus : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded(activate))
        .onChange(of: model.path) { pathText = $0 }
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
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            selection = []
            if e.name == ".." { model.up() } else if e.isDir { model.enter(e) } else { model.open(e) }
        }
        .simultaneousGesture(TapGesture().onEnded {
            activate()
            guard e.name != ".." else { return }
            if NSEvent.modifierFlags.contains(.command) {
                if isSel { selection.remove(e.name) } else { selection.insert(e.name) }
            } else { selection = [e.name] }
        })
    }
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
