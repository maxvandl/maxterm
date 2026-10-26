import XCTest
@testable import MaxTerm

/// Export and import run against their own temporary homes, so they never touch the shared test MAXTERM_HOME
/// beyond the session library (each test uses its own top-level group).
final class ConfigTransferTests: MaxTermTestCase {
    private let fm = FileManager.default
    private var dir: URL!
    private var g = ""

    override func setUp() {
        super.setUp()
        dir = fm.temporaryDirectory.appendingPathComponent("maxterm-transfer-\(UUID().uuidString)")
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        g = "x\(UUID().uuidString.prefix(8))"
    }

    override func tearDown() {
        let lib = SessionLibrary()
        for s in lib.items where s.group.hasPrefix(g) { lib.remove(s) }
        lib.removeGroup(g)
        try? fm.removeItem(at: dir)
        super.tearDown()
    }

    private func write(_ text: String, _ path: String, in home: URL) {
        let url = home.appendingPathComponent(path)
        try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: url)
    }

    private func session(_ name: String, _ host: String, group: String? = nil) -> SavedSession {
        SavedSession(name: name, group: group ?? g, target: SSHTarget(host: host, user: "deploy", port: 2222, identityFile: "~/.ssh/k"))
    }

    func testExportCollectsSettingsSessionsAndFiles() throws {
        let home = dir.appendingPathComponent("src")
        write("{}", "themes/night/scheme.theme", in: home)
        write("png", "themes/night/images/a.png", in: home)
        write("font", "fonts/Mono.ttf", in: home)
        write("junk", "fonts/.DS_Store", in: home)
        write("nope", "fonts/readme.txt", in: home)
        try fm.createSymbolicLink(at: home.appendingPathComponent("themes/leak"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        let settings = Settings(file: home.appendingPathComponent("settings.json"))
        settings.set(.theme, "night"); settings.set(.fontSize, 15.0); settings.set(.recentAddresses, ["a@b"])

        let lib = SessionLibrary()
        lib.upsert(session("web", "10.0.0.1"))
        lib.addGroup("\(g)>empty")

        let bundle = try ConfigTransfer.decode(ConfigTransfer.export(library: lib, settings: settings, home: home))
        XCTAssertEqual(bundle.format, "maxterm-config")
        XCTAssertEqual(bundle.settings, SettingsSnapshot(theme: "night", fontSize: 15, highlightOutput: nil, recentAddresses: ["a@b"]))
        XCTAssertEqual(Set(bundle.files.keys), ["themes/night/scheme.theme", "themes/night/images/a.png", "fonts/Mono.ttf"],
                       "hidden files, symlinks and non-font files are left out")
        XCTAssertEqual(bundle.files["fonts/Mono.ttf"], Data("font".utf8))
        XCTAssertEqual(bundle.sessions.filter { $0.group == g }.map(\.name), ["web"])
        XCTAssertTrue(bundle.groups.contains("\(g)>empty"))
    }

    func testImportMergeAddsUpdatesAndBacksUp() throws {
        let home = dir.appendingPathComponent("dst")
        write(#"{"theme":"old"}"#, "settings.json", in: home)
        write("old scheme", "themes/night/scheme.theme", in: home)
        let settings = Settings(file: home.appendingPathComponent("settings.json"))
        settings.set(.recentAddresses, ["mine"])
        let lib = SessionLibrary()
        let kept = session("kept", "10.0.0.9")
        let same = session("web", "10.0.0.1")
        lib.upsert(kept); lib.upsert(same)

        var incoming = session("web", "10.0.0.2")                    // other id, same group and name → update
        incoming.target.port = 22
        let bundle = ConfigBundle(
            settings: SettingsSnapshot(theme: "night", fontSize: 18, highlightOutput: false, recentAddresses: ["new", "mine"]),
            sessions: [incoming, session("db", "db.internal", group: " \(g) > data "),
                       session("evil", "-oProxyCommand=touch /tmp/x")],
            groups: ["\(g)>spare", g],
            files: ["themes/night/scheme.theme": Data("new scheme".utf8), "fonts/Mono.ttf": Data("font".utf8)])

        let settingsBefore = try Data(contentsOf: home.appendingPathComponent("settings.json"))
        let summary = try ConfigTransfer.apply(bundle, mode: .merge, library: lib, settings: settings, home: home)
        XCTAssertEqual(summary.sessionsAdded, 1)
        XCTAssertEqual(summary.sessionsUpdated, 1)
        XCTAssertEqual(summary.sessionsSkipped, 1)
        XCTAssertEqual(summary.files, 2)
        XCTAssertEqual(summary.groups, 1, "the group that already holds sessions is not an empty group")

        let mine = lib.items.filter { $0.group.hasPrefix(g) }
        XCTAssertEqual(Set(mine.map(\.name)), ["kept", "web", "db"])
        let web = mine.first { $0.name == "web" }!
        XCTAssertEqual(web.id, same.id, "the existing session keeps its id")
        XCTAssertEqual(web.target.host, "10.0.0.2")
        XCTAssertEqual(mine.first { $0.name == "db" }?.group, "\(g)>data")
        XCTAssertTrue(lib.emptyGroups.contains("\(g)>spare"))

        let reread = Settings(file: home.appendingPathComponent("settings.json"))
        XCTAssertEqual(reread.string(.theme), "night")
        XCTAssertEqual(reread.double(.fontSize), 18)
        XCTAssertEqual(reread.bool(.highlightOutput), false)
        XCTAssertEqual(reread.strings(.recentAddresses), ["mine", "new"])

        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("themes/night/scheme.theme"), encoding: .utf8), "new scheme")
        let backup = try XCTUnwrap(summary.backup)
        XCTAssertEqual(try String(contentsOf: backup.appendingPathComponent("themes/night/scheme.theme"), encoding: .utf8), "old scheme")
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("settings.json")), settingsBefore)
        XCTAssertEqual(try fm.attributesOfItem(atPath: home.appendingPathComponent("fonts/Mono.ttf").path)[.posixPermissions] as? Int, 0o600)
    }

    func testImportReplaceMakesImportedSessionsTheOnlyOnes() throws {
        let home = dir.appendingPathComponent("rep")
        let lib = SessionLibrary()
        let before = lib.items                                     // other tests' sessions, restored below
        let groupsBefore = lib.emptyGroups
        defer { _ = lib.importSessions(before, groups: groupsBefore, replace: true) }
        lib.upsert(session("gone", "10.0.0.5"))
        let s = session("only", "10.0.0.6")
        let bundle = ConfigBundle(settings: SettingsSnapshot(), sessions: [s, s], groups: ["\(g)>e"], files: [:])
        let summary = try ConfigTransfer.apply(bundle, mode: .replace, library: lib,
                                               settings: Settings(file: home.appendingPathComponent("settings.json")), home: home)
        XCTAssertEqual(lib.items.map(\.name), ["only"], "duplicates in the file collapse to one")
        XCTAssertEqual(lib.emptyGroups, ["\(g)>e"])
        XCTAssertEqual(summary.sessionsAdded, 1)
        XCTAssertEqual(summary.sessionsRemoved, before.count + 1)
        XCTAssertEqual(SessionLibrary().items.map(\.name), ["only"], "saved to sessions.json")
    }

    func testRejectsForeignAndHostileFiles() throws {
        XCTAssertThrowsError(try ConfigTransfer.decode(Data("[]".utf8))) { XCTAssertEqual($0 as? ConfigTransfer.Failure, .notAConfig) }
        XCTAssertThrowsError(try ConfigTransfer.decode(Data(#"{"format":"maxterm-config","version":99}"#.utf8))) {
            XCTAssertEqual($0 as? ConfigTransfer.Failure, .newerVersion(99))
        }
        for bad in ["../settings.json", "themes/../../x", "themes/a/../../x", "sessions.json", "themes/x", "fonts/a/b.ttf",
                    "fonts/x.sh", "themes/.hidden/scheme.theme", "/themes/a/b", "themes//b", "themes/a/b\u{0}"] {
            XCTAssertFalse(ConfigTransfer.isAllowedPath(bad), bad)
            let bundle = ConfigBundle(settings: SettingsSnapshot(), sessions: [], groups: [], files: [bad: Data()])
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            XCTAssertThrowsError(try ConfigTransfer.decode(enc.encode(bundle)), bad)
        }
        XCTAssertTrue(ConfigTransfer.isAllowedPath("themes/night/images/a.png"))
        XCTAssertTrue(ConfigTransfer.isAllowedPath("fonts/Mono.TTF"))

        // A theme folder symlinked out of the config folder is not written through.
        let home = dir.appendingPathComponent("sym"), outside = dir.appendingPathComponent("outside")
        try fm.createDirectory(at: home.appendingPathComponent("themes"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent("themes/night"), withDestinationURL: outside)
        let bundle = ConfigBundle(settings: SettingsSnapshot(), sessions: [], groups: [],
                                  files: ["themes/night/scheme.theme": Data("x".utf8)])
        XCTAssertThrowsError(try ConfigTransfer.apply(bundle, mode: .merge, library: SessionLibrary(),
                                                      settings: Settings(file: home.appendingPathComponent("settings.json")), home: home))
        XCTAssertFalse(fm.fileExists(atPath: outside.appendingPathComponent("scheme.theme").path))
    }
}

extension ConfigTransferTests {
    /// Sessions that share a name in one group stay separate; a name match pairs with one existing session only.
    func testMergeKeepsSessionsThatShareAName() {
        let lib = SessionLibrary()
        let a = SavedSession(name: "relay", group: g, target: SSHTarget(host: "a.example"))
        let b = SavedSession(name: "relay", group: g, target: SSHTarget(host: "b.example"))
        var r = lib.importSessions([a, b], groups: [], replace: false)
        XCTAssertEqual(r.added, 2)
        XCTAssertEqual(r.updated, 0)

        let c = SavedSession(name: "relay", group: g, target: SSHTarget(host: "c.example"))
        let d = SavedSession(name: "relay", group: g, target: SSHTarget(host: "d.example"))
        let e = SavedSession(name: "relay", group: g, target: SSHTarget(host: "e.example"))
        r = lib.importSessions([c, d, e], groups: [], replace: false)
        XCTAssertEqual(r.updated, 2, "c and d take over a and b")
        XCTAssertEqual(r.added, 1)
        XCTAssertEqual(Set(lib.items.filter { $0.group == g }.map(\.target.host)), ["c.example", "d.example", "e.example"])
    }
}
