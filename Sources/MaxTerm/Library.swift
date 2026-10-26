import Foundation

struct SSHTarget: Codable, Hashable {
    var host: String
    var user: String?
    var port: Int?
    var identityFile: String?
    /// True when `host` is an alias resolved by ~/.ssh/config, so no extra flags are needed.
    var viaAlias = false

    var destination: String { user.map { "\($0)@\(host)" } ?? host }

    /// ssh options, then `--` and the destination. The `--` matters: a host or user from the address bar,
    /// sessions.json, a WindTerm import or ~/.ssh/config that starts with "-" (e.g. "-oProxyCommand=…")
    /// would otherwise be read as an ssh option and could run a local command.
    var sshArgs: [String] {
        if viaAlias { return ["--", host] }
        var a: [String] = []
        if let port { a += ["-p", String(port)] }
        if let identityFile, !identityFile.isEmpty { a += ["-i", (identityFile as NSString).expandingTildeInPath] }
        return a + ["--", destination]
    }

    /// scp options ending with `--`, so the source and destination operands that follow are never options.
    var scpOptions: [String] {
        if viaAlias { return ["--"] }
        var a: [String] = []
        if let port { a += ["-P", String(port)] }
        if let identityFile, !identityFile.isEmpty { a += ["-i", (identityFile as NSString).expandingTildeInPath] }
        return a + ["--"]
    }

    /// Host and user must not look like options or carry whitespace/control characters.
    static func isSafeComponent(_ s: String) -> Bool {
        !s.isEmpty && !s.hasPrefix("-") && !s.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }
    }

    /// Parses "user@host:port", "host" or an ssh-config alias.
    static func parse(_ text: String, aliases: Set<String>) -> SSHTarget? {
        let s = text.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if aliases.contains(s) { return isSafeComponent(s) ? SSHTarget(host: s, viaAlias: true) : nil }
        var rest = s, user: String?, port: Int?
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at]); rest = String(rest[rest.index(after: at)...])
        }
        if let colon = rest.lastIndex(of: ":"), let p = Int(rest[rest.index(after: colon)...]) {
            port = p; rest = String(rest[..<colon])
        }
        guard isSafeComponent(rest), user.map(isSafeComponent) ?? true, (port ?? 22) > 0, (port ?? 22) < 65536 else { return nil }
        return SSHTarget(host: rest, user: user, port: port)
    }
}

struct SavedSession: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var group: String
    var target: SSHTarget
}

/// User-defined sessions (~/.maxterm/sessions.json) and groups created without sessions (~/.maxterm/groups.json).
final class SessionLibrary: ObservableObject {
    @Published fileprivate(set) var items: [SavedSession] = []
    /// Group paths ("prod>web") that exist on their own; groups holding sessions come from the sessions.
    @Published private(set) var emptyGroups: [String] = []
    private let file = AppPaths.sessions
    private let groupsFile = AppPaths.home.appendingPathComponent("groups.json")

    init() {
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([SavedSession].self, from: data) { items = decoded }
        if let data = try? Data(contentsOf: groupsFile),
           let decoded = try? JSONDecoder().decode([String].self, from: data) { emptyGroups = decoded }
    }

    /// Adds a group path; nested groups use ">" ("prod>web").
    func addGroup(_ path: String) {
        let clean = path.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: ">")
        guard !clean.isEmpty, !groups.contains(clean) else { return }
        emptyGroups.append(clean)
        saveGroups()
    }

    /// Whether any session lives in `path` or below it.
    func hasSessions(in path: String) -> Bool {
        items.contains { $0.group == path || $0.group.hasPrefix(path + ">") }
    }

    /// Removes a group with no sessions, including its empty subgroups.
    func removeGroup(_ path: String) {
        guard !hasSessions(in: path) else { return }
        emptyGroups.removeAll { $0 == path || $0.hasPrefix(path + ">") }
        saveGroups()
    }

    private func saveGroups() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(emptyGroups) { try? AppPaths.writePrivate(data, to: groupsFile) }
    }

    func upsert(_ s: SavedSession) {
        if let i = items.firstIndex(where: { $0.id == s.id }) { items[i] = s } else { items.append(s) }
        save()
    }

    func remove(_ s: SavedSession) { items.removeAll { $0.id == s.id }; save() }

    var groups: [String] { Array(Set(items.map(\.group) + emptyGroups)).sorted() }

    fileprivate func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(items) { try? AppPaths.writePrivate(data, to: file) }
    }
}

extension SessionLibrary {
    /// Adds or replaces sessions by id in one write.
    func merge(_ sessions: [SavedSession]) {
        for s in sessions {
            if let i = items.firstIndex(where: { $0.id == s.id }) { items[i] = s } else { items.append(s) }
        }
        save()
    }
}

/// Reads WindTerm's session bookmarks (`<profile>/terminal/user.sessions`, a JSON array).
/// Only SSH entries are imported; saved credentials (`session.autoLogin`) are deliberately ignored.
enum WindTermImport {
    /// Newest `~/.wind/profiles/*/terminal/user.sessions` (profiles.config "path": "~").
    static var defaultFile: URL? {
        let profiles = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".wind/profiles")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil)) ?? []
        let files = dirs.map { $0.appendingPathComponent("terminal/user.sessions") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        func mtime(_ u: URL) -> Date {
            ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date) ?? .distantPast
        }
        return files.max { mtime($0) < mtime($1) }
    }

    static func parse(_ data: Data) -> [SavedSession] {
        guard let entries = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return entries.compactMap { e in
            guard (e["session.protocol"] as? String)?.uppercased() == "SSH",
                  let host = e["session.target"] as? String, !host.isEmpty else { return nil }
            let port = (e["session.port"] as? Int).flatMap { $0 == 22 ? nil : $0 }
            var key = (e["ssh.identityFilePath.macos"] as? String) ?? (e["ssh.identityFilePath"] as? String)
            if let k = key, k.hasPrefix("Users/") { key = "/" + k }          // WindTerm sometimes drops the leading slash
            let target = SSHTarget(host: host, user: e["session.user"] as? String, port: port, identityFile: key)
            return SavedSession(id: (e["session.uuid"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID(),
                                name: (e["session.label"] as? String) ?? host,
                                group: (e["session.group"] as? String) ?? "WindTerm",
                                target: target)
        }
    }

    /// Imports into `library`; returns the number of sessions read, or nil when no file was found.
    @discardableResult
    static func run(into library: SessionLibrary, from file: URL? = defaultFile) -> Int? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        // WindTerm writes a UTF-8 BOM, which JSONSerialization rejects.
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        let sessions = parse(Data(body))
        library.merge(sessions)
        return sessions.count
    }
}
