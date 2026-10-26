import XCTest
@testable import MaxTerm

final class ConfigTests: MaxTermTestCase {
    func testConfigLivesInMaxtermHome() {
        XCTAssertEqual(AppPaths.home.path, ProcessInfo.processInfo.environment["MAXTERM_HOME"])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let a = Settings(file: file)
        a.set(.theme, "night"); a.set(.fontSize, 14.0); a.set(.recentAddresses, ["a@b", "c"])
        let b = Settings(file: file)
        XCTAssertEqual(b.string(.theme), "night")
        XCTAssertEqual(b.double(.fontSize), 14)
        XCTAssertEqual(b.strings(.recentAddresses), ["a@b", "c"])
    }

    func testConfigFilesArePrivate() throws {
        let fm = FileManager.default
        let dirMode = try fm.attributesOfItem(atPath: AppPaths.home.path)[.posixPermissions] as? Int
        XCTAssertEqual(dirMode, 0o700)
        let lib = SessionLibrary()
        lib.upsert(SavedSession(name: "x", group: "g", target: SSHTarget(host: "h")))
        XCTAssertEqual(try fm.attributesOfItem(atPath: AppPaths.sessions.path)[.posixPermissions] as? Int, 0o600)
        lib.remove(lib.items.first { $0.name == "x" }!)
    }
}
