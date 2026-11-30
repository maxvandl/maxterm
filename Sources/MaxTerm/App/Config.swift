import Foundation

/// MaxTerm's configuration directory: `~/.maxterm` (or `$MAXTERM_HOME`).
///
///     ~/.maxterm/settings.json   theme, font size, highlighting, recent addresses
///     ~/.maxterm/sessions.json   saved SSH sessions
///     ~/.maxterm/groups.json     session groups that have no sessions yet
///     ~/.maxterm/themes/         extra themes, one folder per theme (see ThemeLoader)
///     ~/.maxterm/fonts/          fonts registered for the app (.ttf, .otf, .ttc)
enum AppPaths {
    static let home: URL = {
        let fm = FileManager.default
        let url = ProcessInfo.processInfo.environment["MAXTERM_HOME"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".maxterm")
        try? fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        for name in ["settings.json", "sessions.json", "groups.json"] {
            let file = url.appendingPathComponent(name).path
            if fm.fileExists(atPath: file) { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file) }
        }
        return url
    }()

    /// Writes a config file readable only by the user (sessions list hosts, users and key paths).
    static func writePrivate(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static var sessions: URL { home.appendingPathComponent("sessions.json") }
    static var settings: URL { home.appendingPathComponent("settings.json") }
    static var themes: URL { home.appendingPathComponent("themes") }
    static var fonts: URL { home.appendingPathComponent("fonts") }
    /// ssh ControlMaster sockets; 0700 like `home`, so no other user can attach to an open connection.
    static let sockets: URL = {
        let url = home.appendingPathComponent("sockets")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }()
}

/// Settings persisted as pretty-printed JSON in `~/.maxterm/settings.json`.
final class Settings {
    static let shared = Settings()

    enum Key: String, CaseIterable {
        case theme, fontSize, highlightOutput, gpuRendering, recentAddresses, leftDockWidth, rightDockWidth
    }

    private var values: [String: Any] = [:]
    private let file: URL

    init(file: URL = AppPaths.settings) {
        self.file = file
        reload()
    }

    /// Re-reads the file (after an import from the command line, for example).
    func reload() {
        if let data = try? Data(contentsOf: file),
           let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            values = dict
        } else {
            values = [:]
        }
    }

    func string(_ key: Key) -> String? { values[key.rawValue] as? String }
    func double(_ key: Key) -> Double? { (values[key.rawValue] as? NSNumber)?.doubleValue }
    func bool(_ key: Key) -> Bool? { (values[key.rawValue] as? NSNumber)?.boolValue }
    func strings(_ key: Key) -> [String] { values[key.rawValue] as? [String] ?? [] }

    func set(_ key: Key, _ value: Any?) {
        values[key.rawValue] = value
        save()
    }

    var snapshot: SettingsSnapshot {
        SettingsSnapshot(theme: string(.theme), fontSize: double(.fontSize), highlightOutput: bool(.highlightOutput),
                         recentAddresses: values[Key.recentAddresses.rawValue] as? [String])
    }

    /// Takes the values present in an imported snapshot; merging keeps the current recent addresses first.
    func apply(_ s: SettingsSnapshot, merge: Bool) {
        if let v = s.theme { values[Key.theme.rawValue] = v }
        if let v = s.fontSize, v > 0 { values[Key.fontSize.rawValue] = v }
        if let v = s.highlightOutput { values[Key.highlightOutput.rawValue] = v }
        if let v = s.recentAddresses {
            var seen = Set<String>()
            let all = (merge ? strings(.recentAddresses) : []) + v
            values[Key.recentAddresses.rawValue] = all.filter { seen.insert($0).inserted }
        }
        save()
    }

    private func save() {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? AppPaths.writePrivate(data, to: file)
    }
}
