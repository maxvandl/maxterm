import XCTest
@testable import MaxTerm

final class MCPTests: MaxTermTestCase {
    private var server: MCPServer!
    private var tools: SessionTools!
    private var opened: [URL] = []
    /// Unique top-level group per test so tests sharing MAXTERM_HOME don't see each other's sessions.
    private var g = ""

    override func setUp() {
        super.setUp()
        tools = SessionTools(library: SessionLibrary())
        tools.openURL = { [unowned self] in opened.append($0); return true }
        server = MCPServer(tools: tools)
        g = "t\(UUID().uuidString.prefix(8))"
    }

    private func rpc(_ method: String, _ params: [String: Any] = [:], id: Int = 1) -> [String: Any] {
        let msg: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: msg), as: UTF8.self)
        let reply = server.handle(line)!
        return try! JSONSerialization.jsonObject(with: Data(reply.utf8)) as! [String: Any]
    }

    /// Calls a tool; returns (isError, decoded JSON payload or the error text).
    @discardableResult
    private func call(_ name: String, _ args: [String: Any] = [:]) -> (error: Bool, value: Any) {
        let result = rpc("tools/call", ["name": name, "arguments": args])["result"] as! [String: Any]
        let text = ((result["content"] as! [[String: Any]])[0]["text"] as! String)
        let isError = result["isError"] as! Bool
        return (isError, isError ? text : (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text)
    }

    func testInitializeAndList() {
        let r = rpc("initialize", ["protocolVersion": "2025-03-26", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]])
        let result = r["result"] as! [String: Any]
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "maxterm")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        let newer = rpc("initialize", ["protocolVersion": "2099-01-01"])["result"] as! [String: Any]
        XCTAssertEqual(newer["protocolVersion"] as? String, MCPServer.supportedVersions[0])

        XCTAssertNil(server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#), "notifications get no reply")
        let tools = (rpc("tools/list")["result"] as! [String: Any])["tools"] as! [[String: Any]]
        XCTAssertEqual(tools.count, 10)
        for t in tools {
            XCTAssertNotNil(t["inputSchema"] as? [String: Any], "\(t["name"]!)")
            XCTAssertFalse((t["description"] as? String ?? "").isEmpty)
        }
    }

    func testProtocolErrors() {
        let unknown = rpc("resources/list")["error"] as! [String: Any]
        XCTAssertEqual(unknown["code"] as? Int, -32601)
        let badTool = rpc("tools/call", ["name": "rm_rf"])["error"] as! [String: Any]
        XCTAssertEqual(badTool["code"] as? Int, -32602)
        let parse = try! JSONSerialization.jsonObject(with: Data(server.handle("{not json")!.utf8)) as! [String: Any]
        XCTAssertEqual((parse["error"] as? [String: Any])?["code"] as? Int, -32700)
        XCTAssertNil(server.handle("   "))
    }

    func testAddSessionToGroupAndList() {
        let added = call("add_session", ["name": "web-1", "host": "10.1.2.3", "user": "deploy", "port": 2222,
                                         "identity_file": "~/.ssh/id_ed25519", "group": " \(g) > web "])
        XCTAssertFalse(added.error, "\(added.value)")
        let s = added.value as! [String: Any]
        XCTAssertEqual(s["group"] as? String, "\(g)>web")
        XCTAssertEqual(s["destination"] as? String, "deploy@10.1.2.3")
        XCTAssertEqual(s["port"] as? Int, 2222)

        let inParent = call("list_sessions", ["group": g]).value as! [[String: Any]]
        XCTAssertEqual(inParent.map { $0["name"] as? String }, ["web-1"], "subgroups are included")
        let groups = call("list_groups").value as! [[String: Any]]
        XCTAssertEqual(groups.first { $0["group"] as? String == g }?["sessions"] as? Int, 1)
        XCTAssertEqual(groups.first { $0["group"] as? String == "\(g)>web" }?["sessions"] as? Int, 1)
        XCTAssertEqual((call("list_sessions", ["query": "DEPLOY"]).value as! [[String: Any]]).filter { ($0["group"] as? String)?.hasPrefix(g) == true }.count, 1)

        let dup = call("add_session", ["name": "web-1", "host": "10.9.9.9", "group": "\(g)>web"])
        XCTAssertTrue(dup.error)
        XCTAssertTrue(call("list_sessions", ["group": "\(g)>nope"]).error)
    }

    func testRejectsHostileInput() {
        XCTAssertTrue(call("add_session", ["host": "-oProxyCommand=touch /tmp/x", "group": g]).error)
        XCTAssertTrue(call("add_session", ["host": "ok.example", "user": "-oProxyCommand=x", "group": g]).error)
        XCTAssertTrue(call("add_session", ["host": "has space", "group": g]).error)
        XCTAssertTrue(call("add_session", ["host": "ok.example", "port": 70000, "group": g]).error)
        XCTAssertTrue(call("add_session", ["host": "ok.example", "port": 22.5, "group": g]).error)
        XCTAssertTrue(call("add_session", ["host": "", "group": g]).error)
        XCTAssertTrue(call("add_group", ["group": " > "]).error)
        XCTAssertTrue((call("list_sessions", ["group": g]).error))          // nothing was created
    }

    func testUpdateMoveRenameRemove() {
        call("add_session", ["name": "db", "host": "db.internal", "user": "root", "group": "\(g)>a"])
        call("add_session", ["name": "db", "host": "db2.internal", "group": "\(g)>b"])

        let ambiguous = call("update_session", ["session": "db", "user": "x"])
        XCTAssertTrue(ambiguous.error)
        XCTAssertTrue((ambiguous.value as! String).contains("several"))

        let updated = call("update_session", ["session": "\(g)>a>db", "user": "", "port": "2200", "name": "db-a"])
        XCTAssertFalse(updated.error, "\(updated.value)")
        let u = updated.value as! [String: Any]
        XCTAssertNil(u["user"]); XCTAssertEqual(u["port"] as? Int, 2200); XCTAssertEqual(u["name"] as? String, "db-a")

        let moved = call("move_session", ["session": u["id"] as! String, "group": "\(g)>b"]).value as! [String: Any]
        XCTAssertEqual(moved["group"] as? String, "\(g)>b")

        let renamed = call("rename_group", ["group": "\(g)>b", "new_group": "\(g)>live"]).value as! [String: Any]
        XCTAssertEqual(renamed["sessions_moved"] as? Int, 2)
        XCTAssertTrue(call("rename_group", ["group": g, "new_group": "\(g)>inner"]).error, "no moving into itself")

        XCTAssertTrue(call("remove_group", ["group": "\(g)>live"]).error, "group still has sessions")
        for s in call("list_sessions", ["group": g]).value as! [[String: Any]] {
            XCTAssertFalse(call("remove_session", ["session": s["id"] as! String]).error)
        }
        XCTAssertFalse(call("add_group", ["group": "\(g)>empty"]).error)
        XCTAssertFalse(call("remove_group", ["group": g]).error, "empty now")
        XCTAssertTrue(call("list_sessions", ["group": g]).error)
    }

    func testOpenSessionBuildsAppLink() {
        let s = call("add_session", ["name": "mon", "host": "m.internal", "group": g]).value as! [String: Any]
        XCTAssertFalse(call("open_session", ["session": "mon", "kind": "monitor"]).error)
        let url = opened.last!
        XCTAssertEqual(url.scheme, "maxterm"); XCTAssertEqual(url.host, "open")
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(q.first { $0.name == "session" }?.value, s["id"] as? String)
        XCTAssertEqual(q.first { $0.name == "kind" }?.value, "monitor")
        XCTAssertTrue(call("open_session", ["session": "mon", "kind": "rdp"]).error)
        call("remove_session", ["session": s["id"] as! String])
    }

    /// The app side of open_session: only saved sessions open, never hosts from the link itself.
    @MainActor func testAppOpensSavedSessionFromLink() {
        let s = call("add_session", ["name": "files", "host": "f.internal", "group": g]).value as! [String: Any]
        let store = SessionStore()
        store.handle(url: URL(string: "maxterm://open?session=\(s["id"]!)&kind=scp")!)
        XCTAssertEqual(store.sessions.count, 1)
        if case .scp(let t) = store.sessions[0].kind { XCTAssertEqual(t.host, "f.internal") } else { XCTFail("not an SCP tab") }
        store.handle(url: URL(string: "maxterm://open?session=\(UUID().uuidString)")!)
        store.handle(url: URL(string: "maxterm://open?host=evil.example")!)
        store.handle(url: URL(string: "https://open?session=\(s["id"]!)")!)
        XCTAssertEqual(store.sessions.count, 1, "unknown ids, raw hosts and other schemes are ignored")
        call("remove_session", ["session": s["id"] as! String])
    }
}
