import XCTest
import Combine
@testable import MaxTerm

final class SessionTests: MaxTermTestCase {
    func testParseAddress() {
        let t = SSHTarget.parse("root@10.0.0.1:2222", aliases: [])
        XCTAssertEqual(t?.user, "root"); XCTAssertEqual(t?.host, "10.0.0.1"); XCTAssertEqual(t?.port, 2222)
        XCTAssertEqual(t?.sshArgs, ["-p", "2222", "--", "root@10.0.0.1"])
        XCTAssertEqual(SSHTarget.parse("gh", aliases: ["gh"])?.sshArgs, ["--", "gh"])
        XCTAssertNil(SSHTarget.parse("  ", aliases: []))
    }

    func testSessionTreeNesting() {
        let mk = { (g: String, n: String) in SavedSession(name: n, group: g, target: SSHTarget(host: n)) }
        let items = [mk("corp>misc", "b"), mk("corp>misc", "a"), mk("acme", "c")]
        let closed = SessionTree.rows(items) { _ in false }
        XCTAssertEqual(closed.map(\.id), ["g:acme", "g:corp"])
        let open = SessionTree.rows(items) { _ in true }
        let names: [String] = open.map {
            switch $0.kind { case .folder(_, let n, _): return "\($0.depth)/" + n; case .session(let s): return "\($0.depth)-" + s.name }
        }
        XCTAssertEqual(names, ["0/acme", "1-c", "0/corp", "1/misc", "2-a", "2-b"])
    }

    func testLocalSessionUsesZshWithFullEnvironment() {
        let s = Session(kind: .local)
        XCTAssertEqual(s.command.path, "/bin/zsh")
        XCTAssertEqual(s.command.args, ["-l"])
        let env = Set(s.environment)
        XCTAssertTrue(env.contains("SHELL=/bin/zsh"))
        XCTAssertTrue(env.contains("TERM=xterm-256color"))
        if let sock = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] {
            XCTAssertTrue(env.contains("SSH_AUTH_SOCK=" + sock))             // ssh-agent stays reachable
        }
        XCTAssertFalse(Session(kind: .scp(SSHTarget(host: "h"))).isLocal)
    }

    @MainActor func testConnectionStatusForBookmarks() {
        let store = SessionStore()
        let t = SSHTarget(host: "10.9.9.9", user: "root")
        XCTAssertNil(store.connectionStatus(for: t))                           // no tab: no dot
        store.open(.ssh(t), name: "x")
        XCTAssertEqual(store.connectionStatus(for: t), true)                   // green
        var changed = false
        let watch = store.objectWillChange.sink { changed = true }
        store.current!.connected = false
        XCTAssertTrue(changed, "store republishes connection changes")
        XCTAssertEqual(store.connectionStatus(for: t), false)                  // red
        XCTAssertNil(store.connectionStatus(for: SSHTarget(host: "10.9.9.9")))  // different user
        store.close(store.current!)
        XCTAssertNil(store.connectionStatus(for: t))
        watch.cancel()
    }

    func testEmptyGroupsCreateNestAndDelete() {
        let lib = SessionLibrary()
        lib.addGroup(" staging > db ")                                   // trimmed, nested
        lib.addGroup("staging>db")                                        // duplicate ignored
        XCTAssertEqual(lib.emptyGroups, ["staging>db"])
        XCTAssertEqual(SessionLibrary().emptyGroups, ["staging>db"], "persisted in groups.json")

        let rows = SessionTree.rows([], groups: lib.emptyGroups) { _ in true }
        XCTAssertEqual(rows.map(\.id), ["g:staging", "g:staging>db"])

        lib.upsert(SavedSession(name: "pg", group: "staging>db", target: SSHTarget(host: "h")))
        XCTAssertTrue(lib.hasSessions(in: "staging"))
        lib.removeGroup("staging")                                        // refused: has sessions
        XCTAssertEqual(lib.emptyGroups, ["staging>db"])
        lib.remove(lib.items.first { $0.name == "pg" }!)
        lib.removeGroup("staging")                                        // removes subgroups too
        XCTAssertEqual(lib.emptyGroups, [])
    }

    /// Interactive ssh gets keepalives, so a silently dropped connection ends and can be reconnected with Enter.
    func testSSHTabUsesKeepAlive() {
        let cmd = Session(kind: .ssh(SSHTarget(host: "h", user: "u"))).command
        XCTAssertEqual(cmd.path, "/usr/bin/ssh")
        XCTAssertEqual(cmd.args, ["-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=4", "--", "u@h"])
    }
}

final class DockWidthTests: MaxTermTestCase {
    func testDockWidthIsClampedAndPersisted() {
        XCTAssertEqual(DockResizer.clamp(10), DockResizer.range.lowerBound)
        XCTAssertEqual(DockResizer.clamp(5000), DockResizer.range.upperBound)
        XCTAssertEqual(DockResizer.clamp(300), 300)
        let saved = Settings.shared.double(.leftDockWidth)
        defer { Settings.shared.set(.leftDockWidth, saved) }
        Settings.shared.set(.leftDockWidth, 333.0)
        Settings.shared.reload()
        XCTAssertEqual(Settings.shared.double(.leftDockWidth), 333)
    }
}

final class CloneSessionTests: MaxTermTestCase {
    func testCloneGetsFreshIdAndFreeName() {
        let library = SessionLibrary()
        let group = "clone-tests-\(UUID().uuidString)"
        let original = SavedSession(name: "web", group: group, target: SSHTarget(host: "10.0.0.1", user: "root"))
        library.upsert(original)
        let first = library.clone(original)
        XCTAssertNotEqual(first.id, original.id)
        XCTAssertEqual(first.name, "web copy")
        XCTAssertEqual(first.group, group)
        XCTAssertEqual(first.target, original.target)
        library.upsert(first)
        XCTAssertEqual(library.clone(original).name, "web copy 2")
        library.remove(original); library.remove(first)
    }
}
