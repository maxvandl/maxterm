import SwiftUI
import AppKit

struct FileEntry: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let isDir: Bool
    let size: Int64
    let modified: String
}

func runProcess(_ exe: String, _ args: [String]) async -> (out: String, err: String, code: Int32) {
    await withCheckedContinuation { cont in
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            let o = Pipe(), e = Pipe()
            p.standardOutput = o; p.standardError = e; p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch { cont.resume(returning: ("", "\(error)", -1)); return }
            let od = o.fileHandleForReading.readDataToEndOfFile()
            let ed = e.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            cont.resume(returning: (String(decoding: od, as: UTF8.self), String(decoding: ed, as: UTF8.self), p.terminationStatus))
        }
    }
}

func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// Lists and transfers files for the selected session: locally via FileManager, remotely via ssh/scp.
/// Remote calls use BatchMode, so they need key/agent authentication (no password prompts).
@MainActor final class FilerModel: ObservableObject {
    @Published var path = ""
    @Published var entries: [FileEntry] = []
    @Published var loading = false
    @Published var message: String?
    @Published var filter = ""

    private(set) var target: SSHTarget?
    private var configuredFor: String?
    static let sshBase = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8"] + Session.keepAlive
        + multiplexOptions(socketDir: AppPaths.sockets)

    /// One ssh master per host, reused by every ssh/scp call for 60 s after the last one, so a click in the SCP
    /// panel does not pay a full handshake. Empty when the socket path would not fit sun_path (103 bytes).
    nonisolated static func multiplexOptions(socketDir: URL) -> [String] {
        let path = socketDir.appendingPathComponent("%C").path
        guard path.utf8.count + 38 <= 103 else { return [] }      // %C expands to a 40-char hash
        return ["-o", "ControlMaster=auto", "-o", "ControlPath=\(path)", "-o", "ControlPersist=60"]
    }

    func configure(for session: Session?) {
        let key = session.map { $0.id.uuidString } ?? "none"
        guard key != configuredFor else { return }
        configuredFor = key
        entries = []; message = nil; filter = ""
        switch session?.kind {
        case .ssh(let t)?, .scp(let t)?: target = t; path = ""
        default: target = nil; path = NSHomeDirectory()
        }
        reload()
    }

    /// Points the model at a fixed side (local when `target` is nil), as the SCP window's panels do.
    func configure(target: SSHTarget?, path: String) {
        configuredFor = target.map { "scp:" + $0.destination } ?? "scp:local"
        self.target = target
        self.path = path
        entries = []; message = nil; filter = ""
        reload()
    }

    var filtered: [FileEntry] {
        filter.isEmpty ? entries : entries.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    func reload() {
        loading = true; message = nil
        Task {
            if let target { await loadRemote(target) } else { loadLocal() }
            loading = false
        }
    }

    func enter(_ e: FileEntry) {
        guard e.isDir else { return }
        path = (path as NSString).appendingPathComponent(e.name)
        reload()
    }

    func up() {
        guard !path.isEmpty else { return }
        path = (path as NSString).deletingLastPathComponent
        if path.isEmpty { path = "/" }
        reload()
    }

    func open(_ e: FileEntry) {
        if e.isDir { enter(e) } else if target == nil {
            NSWorkspace.shared.open(URL(fileURLWithPath: (path as NSString).appendingPathComponent(e.name)))
        } else { download(e) }
    }

    func reveal(_ e: FileEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (path as NSString).appendingPathComponent(e.name))])
    }

    func download(_ e: FileEntry) {
        guard let target else { return }
        let remote = (path as NSString).appendingPathComponent(e.name)
        let dest = NSHomeDirectory() + "/Downloads/"
        message = "Downloading \(e.name)…"
        Task {
            let r = await runProcess("/usr/bin/scp", Self.sshBase + ["-r"] + target.scpOptions + ["\(target.destination):\(remote)", dest])
            message = r.code == 0 ? "Saved to ~/Downloads/\(e.name)" : r.err.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func upload() {
        guard let target else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let files = panel.urls.map(\.path)
        message = "Uploading…"
        Task {
            let r = await runProcess("/usr/bin/scp", Self.sshBase + ["-r"] + target.scpOptions + files + ["\(target.destination):\(path.isEmpty ? "." : path)/"])
            message = r.code == 0 ? "Uploaded \(files.count) item(s)" : r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            if r.code == 0 { reload() }
        }
    }

    private func loadLocal() {
        let url = URL(fileURLWithPath: path)
        do {
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
            let items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys)
            let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HH:mm"
            entries = items.map { u in
                let v = try? u.resourceValues(forKeys: Set(keys))
                return FileEntry(name: u.lastPathComponent, isDir: v?.isDirectory ?? false,
                                 size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate.map(fmt.string) ?? "")
            }.sorted(by: Self.order)
        } catch { entries = []; message = error.localizedDescription }
    }

    private func loadRemote(_ t: SSHTarget) async {
        let cd = path.isEmpty ? "cd" : "cd \(shellQuote(path))"
        let r = await runProcess("/usr/bin/ssh", Self.sshBase + t.sshArgs + ["\(cd) && pwd && LC_ALL=C ls -lAp"])
        guard r.code == 0 else {
            entries = []
            let err = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            message = err.contains("Permission denied") ? "Needs key/agent auth (password prompts aren't supported here)" : err
            return
        }
        var lines = r.out.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if let pwd = lines.first { path = pwd; lines.removeFirst() }
        entries = lines.compactMap(Self.parseLs).sorted(by: Self.order)
    }

    /// Parses one `ls -lAp` line: perms links owner group size mon day time/year name
    private static func parseLs(_ line: String) -> FileEntry? {
        guard let first = line.first, "-dlcbps".contains(first) else { return nil }
        let f = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
        guard f.count == 9 else { return nil }
        var name = String(f[8])
        if let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
        let isDir = name.hasSuffix("/")
        if isDir { name.removeLast() }
        return FileEntry(name: name, isDir: isDir, size: Int64(f[4]) ?? 0, modified: "\(f[5]) \(f[6]) \(f[7])")
    }

    private static func order(_ a: FileEntry, _ b: FileEntry) -> Bool {
        a.isDir != b.isDir ? a.isDir : a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}

struct FilerPanel: View {
    @EnvironmentObject var store: SessionStore
    @StateObject private var model = FilerModel()
    @ObservedObject private var tm = ThemeManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                IconButton("arrow.up") { model.up() }
                IconButton("arrow.clockwise") { model.reload() }
                if model.target != nil { IconButton("square.and.arrow.up") { model.upload() } }
                Spacer()
                if model.loading { ProgressView().controlSize(.small).padding(.trailing, 8) }
            }
            Text(model.path.isEmpty ? "~" : model.path)
                .font(Theme.font(10)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.head)
                .padding(.horizontal, 10)
            FilterField(text: $model.filter).padding(.vertical, 6)
            if let m = model.message {
                Text(m).font(Theme.font(10)).foregroundStyle(Theme.accent).padding(.horizontal, 10).padding(.bottom, 4)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.filtered) { e in
                        HStack(spacing: 8) {
                            Image(systemName: e.isDir ? "folder" : "doc").frame(width: 14).foregroundStyle(Theme.muted)
                            Text(e.name).font(Theme.font(12)).foregroundStyle(Theme.fg).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            if !e.isDir {
                                Text(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file))
                                    .font(Theme.font(10)).foregroundStyle(Theme.muted)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 3).contentShape(Rectangle())
                        .onTapGesture(count: 2) { model.open(e) }
                        .contextMenu {
                            if e.isDir { Button("Open") { model.enter(e) } }
                            if model.target != nil { Button("Download to ~/Downloads") { model.download(e) } }
                            else { Button("Reveal in Finder") { model.reveal(e) } }
                        }
                    }
                }
            }
        }
        .onAppear { model.configure(for: store.current) }
        .onChange(of: store.selection) { _ in model.configure(for: store.current) }
    }
}
