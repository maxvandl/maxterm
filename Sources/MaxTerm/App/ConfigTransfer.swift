import Foundation

/// A whole MaxTerm configuration in one JSON file, for moving it to another Mac or keeping a copy:
/// settings, saved sessions, empty groups, and the files in ~/.maxterm/themes and ~/.maxterm/fonts.
/// Sessions hold no passwords; identity files are referenced by path and never copied.
struct ConfigBundle: Codable {
    static let formatName = "maxterm-config"
    static let currentVersion = 1

    var format = Self.formatName
    var version = Self.currentVersion
    var exported = Date()
    var settings: SettingsSnapshot
    var sessions: [SavedSession]
    var groups: [String]
    /// Theme and font files by path relative to ~/.maxterm ("themes/night/scheme.theme", "fonts/Mono.ttf").
    var files: [String: Data]
}

/// The user-facing values of settings.json.
struct SettingsSnapshot: Codable, Equatable {
    var theme: String?
    var fontSize: Double?
    var highlightOutput: Bool?
    var recentAddresses: [String]?
}

enum ConfigTransfer {
    enum Mode { case merge, replace }

    struct Summary: Equatable {
        var sessionsAdded = 0, sessionsUpdated = 0, sessionsRemoved = 0, sessionsSkipped = 0
        var groups = 0, files = 0
        var backup: URL?

        var text: String {
            var lines = ["Sessions: \(sessionsAdded) added, \(sessionsUpdated) updated"
                         + (sessionsRemoved > 0 ? ", \(sessionsRemoved) removed" : "")
                         + (sessionsSkipped > 0 ? ", \(sessionsSkipped) skipped as invalid" : ""),
                         "Empty groups: \(groups)", "Theme and font files written: \(files)"]
            if let backup { lines.append("Previous configuration: \(backup.path)") }
            return lines.joined(separator: "\n")
        }
    }

    enum Failure: LocalizedError, Equatable {
        case notAConfig, newerVersion(Int), unsafePath(String), tooLarge

        var errorDescription: String? {
            switch self {
            case .notAConfig: return "The file is not a MaxTerm configuration."
            case .newerVersion(let v): return "The configuration was exported by a newer MaxTerm (format \(v))."
            case .unsafePath(let p): return "The configuration contains a file outside themes and fonts: \(p)"
            case .tooLarge: return "The configuration's files are too large."
            }
        }
    }

    static let fileAreas = ["themes", "fonts"]
    static let fontExtensions: Set<String> = ["ttf", "otf", "ttc"]
    static let maxFileSize = 16 << 20
    static let maxTotalSize = 64 << 20

    // MARK: Export

    static func export(library: SessionLibrary, settings: Settings = .shared, home: URL = AppPaths.home) throws -> Data {
        library.reload()
        var files: [String: Data] = [:]
        for area in fileAreas { collect(home.appendingPathComponent(area), prefix: area, into: &files) }
        let bundle = ConfigBundle(settings: settings.snapshot, sessions: library.items, groups: library.emptyGroups, files: files)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(bundle)
    }

    /// Regular, non-hidden files below `dir`; symlinks are skipped so an export never pulls in files from elsewhere.
    private static func collect(_ dir: URL, prefix: String, into files: inout [String: Data]) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        let base = dir.standardizedFileURL.pathComponents
        for case let url as URL in walker {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, v.isSymbolicLink != true,
                  (v.fileSize ?? 0) <= maxFileSize else { continue }
            let parts = url.standardizedFileURL.pathComponents
            guard parts.count > base.count, Array(parts.prefix(base.count)) == base else { continue }
            let path = ([prefix] + parts.dropFirst(base.count)).joined(separator: "/")
            if isAllowedPath(path), let data = try? Data(contentsOf: url) { files[path] = data }
        }
    }

    // MARK: Import

    /// Reads and checks a configuration file without changing anything.
    static func decode(_ data: Data) throws -> ConfigBundle {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let probe = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              probe["format"] as? String == ConfigBundle.formatName else { throw Failure.notAConfig }
        if let v = probe["version"] as? Int, v > ConfigBundle.currentVersion { throw Failure.newerVersion(v) }
        guard let bundle = try? dec.decode(ConfigBundle.self, from: data) else { throw Failure.notAConfig }
        var total = 0
        for (path, content) in bundle.files {
            guard isAllowedPath(path) else { throw Failure.unsafePath(path) }
            guard content.count <= maxFileSize else { throw Failure.tooLarge }
            total += content.count
        }
        guard total <= maxTotalSize else { throw Failure.tooLarge }
        return bundle
    }

    /// "themes/<name>/…" or "fonts/<file>.ttf|otf|ttc", with no empty, dot or hidden components.
    static func isAllowedPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, fileAreas.contains(parts[0]) else { return false }
        for p in parts.dropFirst() {
            guard !p.isEmpty, !p.hasPrefix("."), !p.contains("\\"),
                  !p.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        }
        if parts[0] == "fonts" {
            return parts.count == 2 && fontExtensions.contains((parts[1] as NSString).pathExtension.lowercased())
        }
        return parts.count >= 3
    }

    /// Applies a decoded configuration. The current settings, sessions, groups and every theme or font file that
    /// would be overwritten are first copied to ~/.maxterm/backups/<time>/.
    /// Merge adds and updates sessions and keeps the others; replace makes the imported sessions and groups the only ones.
    /// Theme and font files are only ever added or overwritten, never deleted.
    @discardableResult
    static func apply(_ bundle: ConfigBundle, mode: Mode, library: SessionLibrary,
                      settings: Settings = .shared, home: URL = AppPaths.home) throws -> Summary {
        let fm = FileManager.default
        var summary = Summary()
        let homeReal = home.resolvingSymlinksInPath().standardizedFileURL.path

        // Back up what is about to change.
        let stamp = DateFormatter.backupStamp.string(from: Date())
        let backup = home.appendingPathComponent("backups/\(stamp)-\(UUID().uuidString.prefix(4))")
        var toBackUp = ["settings.json", "sessions.json", "groups.json"]
        var writes: [(URL, Data)] = []
        for (path, content) in bundle.files.sorted(by: { $0.key < $1.key }) {
            guard isAllowedPath(path) else { throw Failure.unsafePath(path) }
            let url = home.appendingPathComponent(path)
            if let old = try? Data(contentsOf: url) {
                if old == content { continue }
                toBackUp.append(path)
            }
            writes.append((url, content))
        }
        for path in toBackUp where fm.fileExists(atPath: home.appendingPathComponent(path).path) {
            let dest = backup.appendingPathComponent(path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try AppPaths.writePrivate(Data(contentsOf: home.appendingPathComponent(path)), to: dest)
            summary.backup = backup
        }

        // Theme and font files; a folder symlinked out of ~/.maxterm is never written through.
        for (url, content) in writes {
            let dir = url.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard dir.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(homeReal + "/") else {
                throw Failure.unsafePath(String(url.path.dropFirst(home.path.count + 1)))
            }
            try AppPaths.writePrivate(content, to: url)
            summary.files += 1
        }

        // Sessions and groups, checked like the app's own forms.
        var valid: [SavedSession] = []
        for s in bundle.sessions {
            if let clean = sanitized(s) { valid.append(clean) } else { summary.sessionsSkipped += 1 }
        }
        let groups = bundle.groups.map(SessionLibrary.normalizeGroup).filter { !$0.isEmpty }
        let r = library.importSessions(valid, groups: groups, replace: mode == .replace)
        summary.sessionsAdded = r.added
        summary.sessionsUpdated = r.updated
        summary.sessionsRemoved = r.removed
        summary.groups = r.groups

        settings.apply(bundle.settings, merge: mode == .merge)
        return summary
    }

    /// A session as the editor would save it, or nil when the host, user, port or key path is unusable.
    static func sanitized(_ s: SavedSession) -> SavedSession? {
        var s = s
        let t = s.target
        guard SSHTarget.isSafeComponent(t.host), t.user.map(SSHTarget.isSafeComponent) ?? true,
              (1..<65536).contains(t.port ?? 22),
              !(t.identityFile ?? "").unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        s.group = SessionLibrary.normalizeGroup(s.group)
        if s.group.isEmpty { s.group = "Default" }
        s.name = s.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.name.isEmpty { s.name = t.host }
        return s
    }

    // MARK: Command line

    /// `MaxTerm export-config <file|->` and `MaxTerm import-config <file> [--replace]`; returns the exit status.
    static func runCLI(_ args: [String]) -> Int32 {
        func fail(_ message: String) -> Int32 {
            FileHandle.standardError.write(Data((message + "\n").utf8)); return 1
        }
        let usage = "usage: MaxTerm export-config <file|->\n       MaxTerm import-config <file> [--replace]"
        guard let command = args.first else { return fail(usage) }
        let rest = Array(args.dropFirst())
        let paths = rest.filter { !$0.hasPrefix("--") || $0 == "-" }
        let flags = Set(rest.filter { $0.hasPrefix("--") })
        do {
            switch command {
            case "export-config":
                guard paths.count == 1, flags.isEmpty else { return fail(usage) }
                let data = try export(library: SessionLibrary())
                if paths[0] == "-" { FileHandle.standardOutput.write(data) } else {
                    try AppPaths.writePrivate(data, to: URL(fileURLWithPath: paths[0]))
                }
            case "import-config":
                guard paths.count == 1, flags.isSubset(of: ["--replace"]) else { return fail(usage) }
                let bundle = try decode(Data(contentsOf: URL(fileURLWithPath: paths[0])))
                let summary = try apply(bundle, mode: flags.contains("--replace") ? .replace : .merge, library: SessionLibrary())
                print(summary.text)
            default:
                return fail(usage)
            }
        } catch {
            return fail("MaxTerm: \(error.localizedDescription)")
        }
        return 0
    }
}

extension DateFormatter {
    static let backupStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()
}
