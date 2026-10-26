import Foundation

/// Model Context Protocol server over stdio: `MaxTerm mcp`.
/// JSON-RPC 2.0, one message per line; implements initialize, ping, tools/list and tools/call.
final class MCPServer {
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let tools: SessionTools

    init(tools: SessionTools = SessionTools()) { self.tools = tools }

    /// Serves stdin until it closes. Only protocol messages go to stdout; diagnostics go to stderr.
    static func runStdio() {
        let server = MCPServer()
        while let line = readLine(strippingNewline: true) {
            guard let reply = server.handle(line) else { continue }
            FileHandle.standardOutput.write(Data((reply + "\n").utf8))
        }
    }

    private struct RPCError: Error {
        let code: Int
        let message: String
    }

    /// Handles one incoming line; returns the reply line, or nil for notifications and blank lines.
    func handle(_ line: String) -> String? {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let data = line.data(using: .utf8),
              let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let method = message["method"] as? String else { return nil }   // a response to us; we send no requests
        let id = message["id"]
        let params = message["params"] as? [String: Any] ?? [:]
        do {
            let result = try dispatch(method, params)
            guard let id else { return nil }                                      // notification: no reply
            return encode(["jsonrpc": "2.0", "id": id, "result": result])
        } catch let e as RPCError {
            guard let id else { return nil }
            return encode(["jsonrpc": "2.0", "id": id, "error": ["code": e.code, "message": e.message]])
        } catch {
            guard let id else { return nil }
            return encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": "\(error)"]])
        }
    }

    private func dispatch(_ method: String, _ params: [String: Any]) throws -> Any {
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            let version = Self.supportedVersions.contains(requested) ? requested : Self.supportedVersions[0]
            let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
            return [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "maxterm", "title": "MaxTerm", "version": appVersion],
                "instructions": """
                Manages MaxTerm's saved SSH sessions and session groups (~/.maxterm). Groups nest with ">" \
                ("prod>web"). Refer to a session by its id, its name, or "group>name" when names repeat. \
                open_session opens a tab in the running MaxTerm app.
                """,
            ]
        case "ping", "notifications/initialized", "notifications/cancelled":
            return [String: Any]()
        case "tools/list":
            return ["tools": SessionTools.definitions]
        case "tools/call":
            guard let name = params["name"] as? String else { throw RPCError(code: -32602, message: "Missing tool name") }
            guard SessionTools.definitions.contains(where: { $0["name"] as? String == name }) else {
                throw RPCError(code: -32602, message: "Unknown tool: \(name)")
            }
            return tools.call(name, arguments: params["arguments"] as? [String: Any] ?? [:])
        default:
            throw RPCError(code: -32601, message: "Method not found: \(method)")
        }
    }

    private func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Encoding failed"}}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
