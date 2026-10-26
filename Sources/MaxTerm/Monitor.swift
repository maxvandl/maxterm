import Foundation

// Host monitor for an SSH session (btop-style tab, see MonitorView.swift).
// One SSH connection runs a POSIX sh loop on the host that prints /proc, df and ps sections every 2 s;
// this file parses them and turns consecutive frames into rates, percentages and history.

// MARK: - Raw frames

struct CPUTimes: Equatable {
    var total: UInt64
    var idle: UInt64
}

struct ProcStat: Equatable {
    var pid: Int
    var comm: String
    var threads: Int
    var rssPages: UInt64
    var ticks: UInt64            // utime + stime
}

struct NetDev: Equatable {
    var name: String
    var rx: UInt64
    var tx: UInt64
}

struct DiskUsage: Equatable, Identifiable {
    var id: String { mount }
    var filesystem: String
    var mount: String
    var totalKB: UInt64
    var usedKB: UInt64

    var fraction: Double { totalKB > 0 ? Double(usedKB) / Double(totalKB) : 0 }
    /// btop's naming: "/" is "root", other mounts by their last path component.
    var label: String { mount == "/" ? "root" : (mount as NSString).lastPathComponent }
}

/// One sampling round of the remote loop.
struct MonitorFrame: Equatable {
    var cpus: [CPUTimes] = []                 // [0] = all CPUs, then cpu0, cpu1, …
    var mem: [String: UInt64] = [:]           // meminfo keys without ":" → kB
    var load: [Double] = []
    var uptime: Double = 0
    var net: [NetDev] = []
    var disks: [DiskUsage] = []
    var procs: [ProcStat] = []
    var ps: [Int: (user: String, args: String)]?   // only every 5th round

    static func == (a: MonitorFrame, b: MonitorFrame) -> Bool {
        a.cpus == b.cpus && a.mem == b.mem && a.load == b.load && a.uptime == b.uptime && a.net == b.net
            && a.disks == b.disks && a.procs == b.procs && (a.ps == nil) == (b.ps == nil)
    }
}

struct HostInfo: Equatable {
    var model = ""
    var cores = 0
    var hostname = ""
    var ip = ""
}

enum MonitorParser {
    static let interval = 2

    /// POSIX sh, sent base64-encoded so no login shell (bash, zsh, fish, csh) can mangle its quoting.
    static let script = """
    grep -m1 'model name' /proc/cpuinfo
    echo "cores $(grep -c '^processor' /proc/cpuinfo)"
    echo "host $(hostname)"
    echo "ip $(hostname -I 2>/dev/null | cut -d' ' -f1)"
    echo @info
    i=0
    while :; do
    echo @stat; grep '^cpu' /proc/stat
    echo @mem; grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapTotal|SwapFree):' /proc/meminfo
    echo @load; cat /proc/loadavg /proc/uptime
    echo @net; tail -n +3 /proc/net/dev
    echo @df; df -kP 2>/dev/null | tail -n +2
    echo @pstat; cat /proc/[0-9]*/stat 2>/dev/null; echo
    if [ $((i % 5)) -eq 0 ]; then echo @ps; ps -eo pid=,user:16=,args= 2>/dev/null; fi
    echo @end
    i=$((i + 1))
    sleep \(interval)
    done
    """

    static var remoteCommand: String {
        "echo \(Data(script.utf8).base64EncodedString()) | base64 -d | sh"
    }

    static func parseInfo(_ text: String) -> HostInfo {
        var info = HostInfo()
        for line in text.split(separator: "\n").map(String.init) {
            if line.hasPrefix("model name"), let c = line.firstIndex(of: ":") {
                info.model = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("cores ") {
                info.cores = Int(line.dropFirst(6).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("host ") {
                info.hostname = String(line.dropFirst(5))
            } else if line.hasPrefix("ip ") {
                info.ip = String(line.dropFirst(3))
            }
        }
        return info
    }

    private static let skippedFilesystems: Set<String> = ["tmpfs", "devtmpfs", "udev", "overlay", "squashfs", "none",
                                                          "efivarfs", "shm", "cgroup", "cgroup2", "proc", "sysfs"]

    /// Parses one frame (the text between "@stat" and "@end").
    static func parseFrame(_ text: String) -> MonitorFrame {
        var frame = MonitorFrame()
        var section = ""
        var ps: [Int: (user: String, args: String)] = [:]
        var sawPs = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            if line.hasPrefix("@") { section = line; if line == "@ps" { sawPs = true }; continue }
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            switch section {
            case "@stat":
                guard let key = f.first, key.hasPrefix("cpu") else { continue }
                let v = f.dropFirst().prefix(8).compactMap { UInt64($0) }
                guard v.count >= 4 else { continue }
                frame.cpus.append(CPUTimes(total: v.reduce(0, +), idle: v[3] + (v.count > 4 ? v[4] : 0)))
            case "@mem":
                if f.count >= 2, let kb = UInt64(f[1]) { frame.mem[String(f[0].dropLast())] = kb }
            case "@load":
                if f.count >= 4, f[3].contains("/") {
                    frame.load = f.prefix(3).compactMap { Double($0) }
                } else if f.count == 2, let up = Double(f[0]) {
                    frame.uptime = up
                }
            case "@net":
                // "  eth0: 1234 12 0 0 0 0 0 0 5678 …" (rx bytes is field 1, tx bytes field 9)
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                let v = line[line.index(after: colon)...].split(separator: " ").compactMap { UInt64($0) }
                if v.count >= 9 { frame.net.append(NetDev(name: name, rx: v[0], tx: v[8])) }
            case "@df":
                // Filesystem 1024-blocks Used Available Capacity Mounted-on
                guard f.count >= 6, let total = UInt64(f[1]), let used = UInt64(f[2]), total > 0 else { continue }
                let fs = String(f[0]), mount = f[5...].joined(separator: " ")
                if skippedFilesystems.contains(fs) || mount.hasPrefix("/snap") || mount.hasPrefix("/run")
                    || mount.hasPrefix("/sys") || mount.hasPrefix("/dev") || mount.hasPrefix("/proc") { continue }
                frame.disks.append(DiskUsage(filesystem: fs, mount: mount, totalKB: total, usedKB: used))
            case "@pstat":
                if let p = parseProcStat(line) { frame.procs.append(p) }
            case "@ps":
                guard f.count >= 2, let pid = Int(f[0]) else { continue }
                ps[pid] = (String(f[1]), f.count > 2 ? f[2...].joined(separator: " ") : "")
            default: break
            }
        }
        if sawPs { frame.ps = ps }
        return frame
    }

    /// "/proc/<pid>/stat": "1234 (comm with spaces) S 1 …"; comm may contain ')' so split on the last one.
    static func parseProcStat(_ line: String) -> ProcStat? {
        guard let open = line.firstIndex(of: "("), let close = line.lastIndex(of: ")"), open < close,
              let pid = Int(line[..<open].trimmingCharacters(in: .whitespaces)) else { return nil }
        let rest = line[line.index(after: close)...].split(separator: " ")
        // rest[0] = state (field 3); utime = field 14, stime 15, num_threads 20, rss 24.
        guard rest.count > 21, let ut = UInt64(rest[11]), let st = UInt64(rest[12]),
              let threads = Int(rest[17]), let rss = UInt64(rest[21]) else { return nil }
        return ProcStat(pid: pid, comm: String(line[line.index(after: open)..<close]), threads: threads,
                        rssPages: rss, ticks: ut + st)
    }
}

// MARK: - Model

struct ProcRow: Identifiable, Equatable {
    var id: Int { pid }
    var pid: Int
    var program: String
    var command: String
    var threads: Int
    var user: String
    var memBytes: UInt64
    var cpu: Double              // percent of one core, like top
}

@MainActor final class MonitorModel: ObservableObject {
    enum State: Equatable { case connecting, live, stopped(String) }

    static let historyLength = 240            // 8 minutes at 2 s

    @Published private(set) var state: State = .connecting
    @Published private(set) var info = HostInfo()
    @Published private(set) var cpuHistory: [Double] = []      // 0…1
    @Published private(set) var cores: [Double] = []           // 0…1 per core
    @Published private(set) var cpuTotal: Double = 0
    @Published private(set) var load: [Double] = []
    @Published private(set) var uptime: Double = 0
    @Published private(set) var mem: [String: UInt64] = [:]
    @Published private(set) var memHistory: [String: [Double]] = [:]   // "used", "available", "cached", "free"
    @Published private(set) var disks: [DiskUsage] = []
    @Published private(set) var netName = ""
    @Published private(set) var rxRate: Double = 0
    @Published private(set) var txRate: Double = 0
    @Published private(set) var rxTop: Double = 0
    @Published private(set) var txTop: Double = 0
    @Published private(set) var rxTotal: UInt64 = 0
    @Published private(set) var txTotal: UInt64 = 0
    @Published private(set) var rxHistory: [Double] = []
    @Published private(set) var txHistory: [Double] = []
    @Published private(set) var procs: [ProcRow] = []
    @Published private(set) var procCount = 0

    let target: SSHTarget
    private var process: Process?
    private var buffer = ""
    private var stderrText = ""
    private var gotInfo = false
    private var previous: MonitorFrame?
    private var psCache: [Int: (user: String, args: String)] = [:]

    init(target: SSHTarget) { self.target = target }

    func start() {
        guard process == nil else { return }
        state = .connecting
        buffer = ""; stderrText = ""; gotInfo = false; previous = nil
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = FilerModel.sshBase + ["-o", "ServerAliveInterval=15", "-T"] + target.sshArgs + [MonitorParser.remoteCommand]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            guard !text.isEmpty else { return }
            Task { @MainActor in self?.receive(text) }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            guard !text.isEmpty else { return }
            Task { @MainActor in self?.stderrText = String(((self?.stderrText ?? "") + text).suffix(4000)) }
        }
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            let code = proc.terminationStatus
            Task { @MainActor in self?.finished(code) }
        }
        do { try p.run(); process = p } catch { state = .stopped(error.localizedDescription) }
    }

    func stop() { process?.terminate(); process = nil }
    func restart() { stop(); start() }

    func receive(_ text: String) {
        buffer += text
        if !gotInfo, let r = buffer.range(of: "@info\n") {
            info = MonitorParser.parseInfo(String(buffer[..<r.lowerBound]))
            buffer.removeSubrange(..<r.upperBound)
            gotInfo = true
        }
        while let r = buffer.range(of: "@end\n") {
            let block = String(buffer[..<r.lowerBound])
            buffer.removeSubrange(..<r.upperBound)
            ingest(MonitorParser.parseFrame(block))
        }
        if buffer.count > 4 * 1024 * 1024 { buffer = "" }      // never grow without bound on odd output
    }

    func ingest(_ frame: MonitorFrame, interval: Double = Double(MonitorParser.interval)) {
        guard !frame.cpus.isEmpty else { return }
        defer { previous = frame }
        if let ps = frame.ps { psCache = ps }
        load = frame.load
        uptime = frame.uptime
        mem = frame.mem
        disks = frame.disks.sorted { $0.mount == "/" || ($1.mount != "/" && $0.mount < $1.mount) }
        guard let prev = previous, prev.cpus.count == frame.cpus.count else { return }

        // CPU
        func usage(_ a: CPUTimes, _ b: CPUTimes) -> Double {
            guard b.total > a.total else { return 0 }
            let idle = Double(b.idle &- a.idle), total = Double(b.total - a.total)
            return max(0, min(1, 1 - idle / total))
        }
        cpuTotal = usage(prev.cpus[0], frame.cpus[0])
        cores = zip(prev.cpus.dropFirst(), frame.cpus.dropFirst()).map(usage)
        Self.push(&cpuHistory, cpuTotal)

        // Memory history (fractions of MemTotal)
        if let total = frame.mem["MemTotal"], total > 0 {
            let avail = frame.mem["MemAvailable"] ?? 0
            let cached = (frame.mem["Cached"] ?? 0) + (frame.mem["Buffers"] ?? 0)
            let values: [String: UInt64] = ["used": total - min(avail, total), "available": avail,
                                            "cached": cached, "free": frame.mem["MemFree"] ?? 0]
            for (k, v) in values { Self.push(&memHistory[k, default: []], Double(v) / Double(total)) }
        }

        // Network: the busiest non-loopback interface
        let candidates = frame.net.filter { $0.name != "lo" }
        if let dev = candidates.max(by: { $0.rx + $0.tx < $1.rx + $1.tx }),
           let old = prev.net.first(where: { $0.name == dev.name }) {
            netName = dev.name
            rxRate = Double(dev.rx &- old.rx) / interval
            txRate = Double(dev.tx &- old.tx) / interval
            if dev.rx < old.rx { rxRate = 0 }
            if dev.tx < old.tx { txRate = 0 }
            rxTop = max(rxTop, rxRate); txTop = max(txTop, txRate)
            rxTotal = dev.rx; txTotal = dev.tx
            Self.push(&rxHistory, rxRate); Self.push(&txHistory, txRate)
        }

        // Processes: CPU% from tick deltas, relative to one core (top's default)
        let elapsed = Double(frame.cpus[0].total &- prev.cpus[0].total)
        let coreCount = Double(max(1, frame.cpus.count - 1))
        let oldTicks = Dictionary(prev.procs.map { ($0.pid, $0.ticks) }, uniquingKeysWith: { a, _ in a })
        let rows: [ProcRow] = frame.procs.map { p in
            let delta = oldTicks[p.pid].map { p.ticks >= $0 ? Double(p.ticks - $0) : 0 } ?? 0
            let cpu = elapsed > 0 ? delta / (elapsed / coreCount) * 100 : 0
            let ps = psCache[p.pid]
            return ProcRow(pid: p.pid, program: p.comm, command: ps?.args.isEmpty == false ? ps!.args : "[\(p.comm)]",
                           threads: p.threads, user: ps?.user ?? "", memBytes: p.rssPages * 4096, cpu: cpu)
        }
        procCount = rows.count
        procs = Array(rows.sorted { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.memBytes > $1.memBytes }.prefix(60))
        state = .live
    }

    private static func push(_ list: inout [Double], _ value: Double) {
        list.append(value)
        if list.count > historyLength { list.removeFirst(list.count - historyLength) }
    }

    private func finished(_ code: Int32) {
        process = nil
        let err = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if err.contains("/proc/") || err.contains("No such file") {
            state = .stopped("This host has no /proc (only Linux hosts are supported)")
        } else if err.contains("Permission denied") {
            state = .stopped("Needs key or ssh-agent authentication")
        } else {
            state = .stopped(err.isEmpty ? "Connection closed (exit \(code))" : String(err.suffix(300)))
        }
    }
}

// MARK: - Formatting (btop-style units)

enum Units {
    static func bytes(_ v: Double, short: Bool = false) -> String {
        let units = short ? ["B", "K", "M", "G", "T"] : ["Byte", "KiB", "MiB", "GiB", "TiB"]
        var x = v, i = 0
        while x >= 1024, i < units.count - 1 { x /= 1024; i += 1 }
        if i == 0 { return "\(Int(x))\(short ? "" : " ")\(units[0])" }
        return String(format: x >= 100 ? "%.0f%@%@" : "%.1f%@%@", x, short ? "" : " ", units[i])
    }

    static func rate(_ bytesPerSecond: Double) -> String { bytes(bytesPerSecond) + "/s" }

    static func uptime(_ s: Double) -> String {
        let t = Int(s), d = t / 86400, h = t % 86400 / 3600, m = t % 3600 / 60
        return d > 0 ? "up \(d)d \(String(format: "%02d:%02d", h, m))" : "up \(String(format: "%02d:%02d", h, m))"
    }
}
