import Foundation
import AppKit

/// The MCP tools: saved sessions and groups in ~/.maxterm, plus opening a session in the running app.
/// Every input is validated like the app's own forms (hosts and users can't look like ssh options).
final class SessionTools {
    private let library: SessionLibrary
    /// Opens maxterm:// URLs; replaced in tests.
    var openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    init(library: SessionLibrary = SessionLibrary()) { self.library = library }

    struct ToolError: Error { let message: String }

    // MARK: Definitions

    private static let sessionRef: [String: Any] = [
        "type": "string",
        "description": "Session id, name, or \"group>name\" when the name is not unique",
    ]
    private static let groupPath: [String: Any] = [
        "type": "string",
        "description": "Group path; nested groups are separated by \">\", e.g. \"prod>web\"",
    ]

    private static func tool(_ name: String, _ title: String, _ description: String, properties: [String: Any] = [:],
                             required: [String] = [], readOnly: Bool = false, destructive: Bool = false) -> [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required,
                            "additionalProperties": false] as [String: Any],
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": destructive, "openWorldHint": false],
        ]
    }

    static let definitions: [[String: Any]] = [
        tool("list_sessions", "List sessions", "List saved SSH sessions, optionally within a group (including subgroups) or matching text.",
             properties: ["group": groupPath,
                          "query": ["type": "string", "description": "Text to find in names, hosts or users"]],
             readOnly: true),
        tool("list_groups", "List groups", "List session groups with the number of sessions in each (subgroups included).",
             readOnly: true),
        tool("add_session", "Add session", "Save a new SSH session, creating its group if needed.",
             properties: [
                "name": ["type": "string", "description": "Display name; defaults to the host"],
                "host": ["type": "string", "description": "Host name or IP address"],
                "user": ["type": "string", "description": "Login user"],
                "port": ["type": "integer", "minimum": 1, "maximum": 65535, "description": "SSH port (default 22)"],
                "identity_file": ["type": "string", "description": "Private key path, e.g. ~/.ssh/id_ed25519"],
                "group": groupPath,
             ], required: ["host"]),
        tool("update_session", "Update session", "Change fields of a saved session. Pass an empty string to clear user, port or identity_file.",
             properties: [
                "session": sessionRef,
                "name": ["type": "string"], "host": ["type": "string"], "user": ["type": "string"],
                "port": ["type": ["integer", "string"]], "identity_file": ["type": "string"], "group": groupPath,
             ], required: ["session"]),
        tool("move_session", "Move session", "Move a session to another group (created if needed).",
             properties: ["session": sessionRef, "group": groupPath], required: ["session", "group"]),
        tool("remove_session", "Remove session", "Delete a saved session.",
             properties: ["session": sessionRef], required: ["session"], destructive: true),
        tool("add_group", "Add group", "Create an empty session group.",
             properties: ["group": groupPath], required: ["group"]),
        tool("rename_group", "Rename group", "Rename or move a group together with its sessions and subgroups.",
             properties: ["group": groupPath, "new_group": groupPath], required: ["group", "new_group"]),
        tool("remove_group", "Remove group", "Delete a group that contains no sessions (its empty subgroups go too).",
             properties: ["group": groupPath], required: ["group"], destructive: true),
        tool("open_session", "Open session", "Open a saved session in a new MaxTerm tab (starts MaxTerm if needed).",
             properties: ["session": sessionRef,
                          "kind": ["type": "string", "enum": ["terminal", "scp", "monitor"],
                                   "description": "terminal (default), scp (two-panel file transfer) or monitor (CPU/memory)"]],
             required: ["session"]),
    ]

    // MARK: Dispatch

    /// Runs a tool and wraps the outcome as an MCP tool result (errors are results with isError, not RPC errors).
    func call(_ name: String, arguments a: [String: Any]) -> [String: Any] {
        library.reload()                      // the app may have changed the files since the last call
        do {
            let value = try run(name, a)
            let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]], "isError": false]
        } catch let e as ToolError {
            return ["content": [["type": "text", "text": e.message]], "isError": true]
        } catch {
            return ["content": [["type": "text", "text": "\(error)"]], "isError": true]
        }
    }

    private func run(_ name: String, _ a: [String: Any]) throws -> Any {
        switch name {
        case "list_sessions":
            var list = library.items
            if let g = a["group"] as? String {
                let group = SessionLibrary.normalizeGroup(g)
                guard library.allGroups.contains(group) else { throw ToolError(message: "No group \"\(group)\"") }
                list = list.filter { $0.group == group || $0.group.hasPrefix(group + ">") }
            }
            if let q = a["query"] as? String, !q.isEmpty {
                list = list.filter { [$0.name, $0.target.host, $0.target.user ?? ""].contains { $0.localizedCaseInsensitiveContains(q) } }
            }
            return list.sorted { ($0.group, $0.name) < ($1.group, $1.name) }.map(Self.json)

        case "list_groups":
            return library.allGroups.map { g in
                ["group": g, "sessions": library.items.filter { $0.group == g || $0.group.hasPrefix(g + ">") }.count] as [String: Any]
            }

        case "add_session":
            let target = try makeTarget(host: try string(a, "host", required: true)!, user: string(a, "user"),
                                        port: try port(a["port"]), identityFile: string(a, "identity_file"))
            let group = SessionLibrary.normalizeGroup(string(a, "group") ?? "Default")
            let name = (string(a, "name").flatMap { $0.isEmpty ? nil : $0 }) ?? target.host
            guard !group.isEmpty else { throw ToolError(message: "Group name is empty") }
            if library.items.contains(where: { $0.group == group && $0.name == name }) {
                throw ToolError(message: "\"\(name)\" already exists in \(group); pick another name or use update_session")
            }
            let session = SavedSession(name: name, group: group, target: target)
            library.upsert(session)
            return Self.json(session)

        case "update_session":
            var s = try resolve(a["session"])
            if let name = string(a, "name") {
                guard !name.isEmpty else { throw ToolError(message: "name cannot be empty") }
                s.name = name
            }
            let host = string(a, "host") ?? s.target.host
            let user = a["user"] == nil ? s.target.user : string(a, "user").flatMap { $0.isEmpty ? nil : $0 }
            let port: Int? = a["port"] == nil ? s.target.port : try self.port(a["port"])
            let identity = a["identity_file"] == nil ? s.target.identityFile
                : string(a, "identity_file").flatMap { $0.isEmpty ? nil : $0 }
            s.target = try makeTarget(host: host, user: user, port: port, identityFile: identity)
            if let g = string(a, "group") { s.group = try nonEmptyGroup(g) }
            library.upsert(s)
            return Self.json(s)

        case "move_session":
            var s = try resolve(a["session"])
            s.group = try nonEmptyGroup(try string(a, "group", required: true)!)
            library.upsert(s)
            return Self.json(s)

        case "remove_session":
            let s = try resolve(a["session"])
            library.remove(s)
            return ["removed": Self.json(s)]

        case "add_group":
            let group = try nonEmptyGroup(try string(a, "group", required: true)!)
            if library.allGroups.contains(group) { return ["group": group, "created": false] }
            library.addGroup(group)
            return ["group": group, "created": true]

        case "rename_group":
            let old = try nonEmptyGroup(try string(a, "group", required: true)!)
            let new = try nonEmptyGroup(try string(a, "new_group", required: true)!)
            guard library.allGroups.contains(old) else { throw ToolError(message: "No group \"\(old)\"") }
            guard !new.hasPrefix(old + ">") else { throw ToolError(message: "Cannot move a group into itself") }
            let moved = library.items.filter { $0.group == old || $0.group.hasPrefix(old + ">") }.count
            library.renameGroup(old, to: new)
            return ["group": new, "sessions_moved": moved]

        case "remove_group":
            let group = try nonEmptyGroup(try string(a, "group", required: true)!)
            guard library.allGroups.contains(group) else { throw ToolError(message: "No group \"\(group)\"") }
            guard !library.hasSessions(in: group) else {
                throw ToolError(message: "\"\(group)\" still has sessions; move or remove them first")
            }
            library.removeGroup(group)
            return ["removed": group]

        case "open_session":
            let s = try resolve(a["session"])
            let kind = string(a, "kind") ?? "terminal"
            guard ["terminal", "scp", "monitor"].contains(kind) else { throw ToolError(message: "kind must be terminal, scp or monitor") }
            var c = URLComponents()
            c.scheme = "maxterm"; c.host = "open"
            c.queryItems = [URLQueryItem(name: "session", value: s.id.uuidString), URLQueryItem(name: "kind", value: kind)]
            guard let url = c.url, openURL(url) else {
                throw ToolError(message: "Could not reach MaxTerm.app (install it in Applications so maxterm:// links work)")
            }
            return ["opened": Self.json(s), "kind": kind]

        default:
            throw ToolError(message: "Unknown tool: \(name)")
        }
    }

    // MARK: Helpers

    static func json(_ s: SavedSession) -> [String: Any] {
        var d: [String: Any] = ["id": s.id.uuidString, "name": s.name, "group": s.group, "host": s.target.host,
                                "destination": s.target.destination]
        if let u = s.target.user { d["user"] = u }
        if let p = s.target.port { d["port"] = p }
        if let k = s.target.identityFile { d["identity_file"] = k }
        return d
    }

    private func string(_ a: [String: Any], _ key: String, required: Bool) throws -> String? {
        let v = (a[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if required, v?.isEmpty ?? true { throw ToolError(message: "\(key) is required") }
        return v
    }

    private func string(_ a: [String: Any], _ key: String) -> String? {
        (a[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func port(_ value: Any?) throws -> Int? {
        switch value {
        case nil, is NSNull: return nil
        case let s as String where s.trimmingCharacters(in: .whitespaces).isEmpty: return nil
        case let s as String: guard let p = Int(s) else { throw ToolError(message: "port must be a number") }; return try port(p)
        case let n as NSNumber:
            let p = n.intValue
            guard Double(p) == n.doubleValue, (1...65535).contains(p) else { throw ToolError(message: "port must be 1–65535") }
            return p == 22 ? nil : p
        default: throw ToolError(message: "port must be a number")
        }
    }

    private func makeTarget(host: String, user: String?, port: Int?, identityFile: String?) throws -> SSHTarget {
        guard SSHTarget.isSafeComponent(host) else { throw ToolError(message: "Invalid host \"\(host)\"") }
        if let user, !user.isEmpty, !SSHTarget.isSafeComponent(user) { throw ToolError(message: "Invalid user \"\(user)\"") }
        if let identityFile, identityFile.contains(where: { $0.isNewline }) { throw ToolError(message: "Invalid identity_file") }
        return SSHTarget(host: host, user: user?.isEmpty == true ? nil : user, port: port,
                         identityFile: identityFile?.isEmpty == true ? nil : identityFile)
    }

    private func nonEmptyGroup(_ raw: String) throws -> String {
        let g = SessionLibrary.normalizeGroup(raw)
        guard !g.isEmpty else { throw ToolError(message: "Group name is empty") }
        return g
    }

    /// Finds a session by id, by unique name, or by "group>name".
    private func resolve(_ value: Any?) throws -> SavedSession {
        guard let ref = (value as? String)?.trimmingCharacters(in: .whitespaces), !ref.isEmpty else {
            throw ToolError(message: "session is required")
        }
        if let id = UUID(uuidString: ref), let s = library.items.first(where: { $0.id == id }) { return s }
        if let gt = ref.range(of: ">", options: .backwards) {
            let group = SessionLibrary.normalizeGroup(String(ref[..<gt.lowerBound]))
            let name = ref[gt.upperBound...].trimmingCharacters(in: .whitespaces)
            if let s = library.items.first(where: { $0.group == group && $0.name == name }) { return s }
        }
        let matches = library.items.filter { $0.name.caseInsensitiveCompare(ref) == .orderedSame }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty { throw ToolError(message: "No session \"\(ref)\"") }
        let options = matches.map { "\($0.group)>\($0.name) (\($0.id.uuidString))" }.joined(separator: ", ")
        throw ToolError(message: "\"\(ref)\" matches several sessions: \(options)")
    }
}
