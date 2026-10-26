import Foundation

/// MaxTerm's configuration directory: `~/.maxterm` (or `$MAXTERM_HOME`).
///
///     ~/.maxterm/settings.json   theme, font size, highlighting, recent addresses, WindTerm.app location
///     ~/.maxterm/sessions.json   saved SSH sessions
///     ~/.maxterm/themes/         extra themes in WindTerm's format (one folder per theme)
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
        // Earlier builds kept sessions in Application Support (as MaxTerm, before that WindTermSwift).
        let sessions = url.appendingPathComponent("sessions.json")
        if ProcessInfo.processInfo.environment["MAXTERM_HOME"] == nil, !fm.fileExists(atPath: sessions.path) {
            let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            for old in ["MaxTerm", "WindTermSwift"] {
                let file = support.appendingPathComponent(old).appendingPathComponent("sessions.json")
                if fm.fileExists(atPath: file.path) { try? fm.moveItem(at: file, to: sessions); break }
            }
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
}

/// Settings persisted as pretty-printed JSON in `~/.maxterm/settings.json`.
final class Settings {
    static let shared = Settings()

    enum Key: String, CaseIterable {
        case theme, fontSize, highlightOutput, recentAddresses, windtermImported
        /// Path to WindTerm.app, for its themes and fonts (also searched: /Applications, ~/Applications).
        case windtermApp
    }

    private var values: [String: Any]
    private let file: URL

    init(file: URL = AppPaths.settings) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            values = dict
        } else {
            values = [:]
            if file == AppPaths.settings, ProcessInfo.processInfo.environment["MAXTERM_HOME"] == nil {
                migrateFromUserDefaults()
            }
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

    private func save() {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? AppPaths.writePrivate(data, to: file)
    }

    /// Earlier builds stored settings in UserDefaults (bundle id, or the WindTermSwift/MaxTerm process name).
    private func migrateFromUserDefaults() {
        let domains = ["app.maxterm.MaxTerm", "MaxTerm", "WindTermSwift"]
        for domain in domains {
            guard let old = UserDefaults.standard.persistentDomain(forName: domain) else { continue }
            for key in [Key.theme, .fontSize, .highlightOutput, .windtermImported] where values[key.rawValue] == nil {
                if let v = old[key.rawValue] { values[key.rawValue] = v }
            }
            if values[Key.recentAddresses.rawValue] == nil, let raw = old["recentAddresses"] as? String, !raw.isEmpty {
                values[Key.recentAddresses.rawValue] = raw.split(separator: "\n").map(String.init)
            }
        }
        if !values.isEmpty { save() }
    }
}
