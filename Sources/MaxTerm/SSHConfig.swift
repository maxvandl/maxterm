import Foundation

struct SSHHost: Identifiable, Hashable {
    var id: String { alias }
    let alias: String
    var hostName: String?
    var user: String?
    var port: String?

    var target: SSHTarget { SSHTarget(host: alias, viaAlias: true) }
}

enum SSHConfig {
    /// Parses Host blocks from ~/.ssh/config, skipping wildcard patterns.
    static func load(path: String = NSHomeDirectory() + "/.ssh/config") -> [SSHHost] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        var hosts: [SSHHost] = []
        var current: [SSHHost] = []

        func flush() { hosts += current; current = [] }

        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
            guard parts.count == 2 else { continue }
            let key = parts[0].lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespaces)

            switch key {
            case "host":
                flush()
                current = value.split(separator: " ")
                    .map(String.init)
                    .filter { !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!") }
                    .map { SSHHost(alias: $0) }
            case "hostname": for i in current.indices { current[i].hostName = value }
            case "user": for i in current.indices { current[i].user = value }
            case "port": for i in current.indices { current[i].port = value }
            default: break
            }
        }
        flush()
        return hosts
    }
}
