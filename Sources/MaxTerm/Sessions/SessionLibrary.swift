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
    /// sessions.json or ~/.ssh/config that starts with "-" (e.g. "-oProxyCommand=…")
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
    @Published private(set) var items: [SavedSession] = []
    /// Group paths ("prod>web") that exist on their own; groups holding sessions come from the sessions.
    @Published private(set) var emptyGroups: [String] = []
    private let file = AppPaths.sessions
    private let groupsFile = AppPaths.home.appendingPathComponent("groups.json")
    private var watcher: DispatchSourceFileSystemObject?
    private var pendingReload: DispatchWorkItem?

    init() { reload() }

    /// Re-reads sessions.json and groups.json (other processes, such as `MaxTerm mcp`, edit them too).
    func reload() {
        let sessions = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([SavedSession].self, from: $0) } ?? []
        let groups = (try? Data(contentsOf: groupsFile)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        if sessions != items { items = sessions }
        if groups != emptyGroups { emptyGroups = groups }
    }

    /// Reloads on the main queue whenever a file in ~/.maxterm changes. Writes are atomic renames,
    /// so the folder is watched rather than the files themselves.
    func watchForChanges() {
        guard watcher == nil else { return }
        let fd = open(AppPaths.home.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            self?.pendingReload?.cancel()
            let work = DispatchWorkItem { self?.reload() }
            self?.pendingReload = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    deinit { watcher?.cancel() }

    // MARK: Groups

    /// "a > b >  c" → "a>b>c"; nested groups are written with ">".
    static func normalizeGroup(_ path: String) -> String {
        path.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ">")
    }

    var groups: [String] { Array(Set(items.map(\.group) + emptyGroups)).sorted() }

    /// Every group path including the parents of nested groups ("prod", "prod>web").
    var allGroups: [String] {
        var all = Set<String>()
        for g in groups {
            var parts: [Substring] = []
            for p in g.split(separator: ">") { parts.append(p); all.insert(parts.joined(separator: ">")) }
        }
        return all.sorted()
    }

    /// Adds a group path; nested groups use ">" ("prod>web").
    func addGroup(_ path: String) {
        let clean = Self.normalizeGroup(path)
        guard !clean.isEmpty, !allGroups.contains(clean) else { return }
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

    /// Renames or moves a group with everything below it: "prod" → "live" turns "prod>web" into "live>web".
    func renameGroup(_ old: String, to new: String) {
        let old = Self.normalizeGroup(old), new = Self.normalizeGroup(new)
        guard !old.isEmpty, !new.isEmpty, old != new else { return }
        func moved(_ g: String) -> String? {
            g == old ? new : g.hasPrefix(old + ">") ? new + g.dropFirst(old.count) : nil
        }
        for i in items.indices { if let g = moved(items[i].group) { items[i].group = g } }
        emptyGroups = Array(Set(emptyGroups.map { moved($0) ?? $0 })).sorted()
        save()
        saveGroups()
    }

    private func saveGroups() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(emptyGroups) { try? AppPaths.writePrivate(data, to: groupsFile) }
    }

    // MARK: Sessions

    func upsert(_ s: SavedSession) {
        if let i = items.firstIndex(where: { $0.id == s.id }) { items[i] = s } else { items.append(s) }
        save()
    }

    func remove(_ s: SavedSession) { items.removeAll { $0.id == s.id }; save() }

    /// A copy of `s` with a new id and a name that is free in its group ("web copy", "web copy 2", ...).
    func clone(_ s: SavedSession) -> SavedSession {
        let taken = Set(items.filter { $0.group == s.group }.map(\.name))
        var name = s.name + " copy"
        var n = 2
        while taken.contains(name) { name = "\(s.name) copy \(n)"; n += 1 }
        return SavedSession(name: name, group: s.group, target: s.target)
    }

    /// Adds imported sessions and groups. Merging updates sessions with the same id (or the same group and name)
    /// and keeps the rest; replacing makes the imported sessions and groups the whole library.
    func importSessions(_ sessions: [SavedSession], groups: [String], replace: Bool)
        -> (added: Int, updated: Int, removed: Int, groups: Int) {
        reload()
        var seen = Set<UUID>()
        let incoming = sessions.filter { seen.insert($0.id).inserted }
        let ids = Set(incoming.map(\.id))
        var added = 0, updated = 0, removed = 0
        if replace {
            removed = items.filter { !ids.contains($0.id) }.count
            updated = items.count - removed
            added = incoming.count - updated
            items = incoming
            emptyGroups = []
        } else {
            // A name match only pairs with a session that existed before the import, and only once, so sessions
            // that share a name in one group (in the file or here) never collapse into one.
            let existing = items.count
            var matched = Set<Int>()
            for s in incoming {
                if let i = items.firstIndex(where: { $0.id == s.id })
                    ?? items.indices.prefix(existing).first(where: { !matched.contains($0) && items[$0].group == s.group
                                                                     && items[$0].name == s.name && !ids.contains(items[$0].id) }) {
                    matched.insert(i)
                    items[i] = SavedSession(id: items[i].id, name: s.name, group: s.group, target: s.target)
                    updated += 1
                } else {
                    items.append(s)
                    added += 1
                }
            }
        }
        let newGroups = Set(groups).filter { !emptyGroups.contains($0) && !hasSessions(in: $0) }
        emptyGroups = (emptyGroups + newGroups).filter { !hasSessions(in: $0) }.sorted()
        save()
        saveGroups()
        return (added, updated, removed, newGroups.count)
    }

    private func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(items) { try? AppPaths.writePrivate(data, to: file) }
    }
}
