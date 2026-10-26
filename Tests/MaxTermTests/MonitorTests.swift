import XCTest
@testable import MaxTerm

final class MonitorTests: MaxTermTestCase {
    private static func frameText(cpu: [Int], core0: [Int], core1: [Int], rx: Int, tx: Int, ticks: Int, ps: Bool) -> String {
        """
        @stat
        cpu  \(cpu.map(String.init).joined(separator: " "))
        cpu0 \(core0.map(String.init).joined(separator: " "))
        cpu1 \(core1.map(String.init).joined(separator: " "))
        @mem
        MemTotal:        8000000 kB
        MemFree:         1000000 kB
        MemAvailable:    2000000 kB
        Buffers:          100000 kB
        Cached:           900000 kB
        SwapTotal:       1048576 kB
        SwapFree:         524288 kB
        @load
        0.52 0.58 0.59 1/389 12345
        331502.17 1251231.55
        @net
            lo: 999999 10 0 0 0 0 0 0 999999 10 0 0 0 0 0 0
          eth0: \(rx) 100 0 0 0 0 0 0 \(tx) 90 0 0 0 0 0 0
        @df
        /dev/sda1 61255492 4500000 56739108 7% /
        tmpfs 2000000 0 2000000 0% /run
        /dev/loop0 64000 64000 0 100% /snap/core/1
        /dev/sdb1 1000000 500000 500000 50% /srv/data files
        @pstat
        42 (nginx: worker (a)) S 1 42 42 0 -1 4194624 100 0 0 0 \(ticks) 0 0 0 20 0 3 0 100 1000 2048 0 0
        7 (kworker/0:1) I 2 0 0 0 -1 69238880 0 0 0 0 0 0 0 0 20 0 1 0 50 0 0 0 0
        \(ps ? "@ps\n   42 www-data         nginx: worker process\n    7 root             \n" : "")
        """
    }

    func testMonitorParseFrame() {
        let f = MonitorParser.parseFrame(Self.frameText(cpu: [100, 0, 100, 700, 100, 0, 0, 0], core0: [50, 0, 50, 350, 50, 0, 0, 0],
                                                        core1: [50, 0, 50, 350, 50, 0, 0, 0], rx: 1000, tx: 500, ticks: 10, ps: true))
        XCTAssertEqual(f.cpus.count, 3)
        XCTAssertEqual(f.cpus[0], CPUTimes(total: 1000, idle: 800))
        XCTAssertEqual(f.mem["MemAvailable"], 2_000_000)
        XCTAssertEqual(f.load, [0.52, 0.58, 0.59])
        XCTAssertEqual(f.uptime, 331502.17)
        XCTAssertEqual(f.net, [NetDev(name: "lo", rx: 999999, tx: 999999), NetDev(name: "eth0", rx: 1000, tx: 500)])
        XCTAssertEqual(f.disks.map(\.mount), ["/", "/srv/data files"])           // tmpfs, /run, /snap skipped
        XCTAssertEqual(f.disks.map(\.label), ["root", "data files"])
        XCTAssertEqual(f.procs.first, ProcStat(pid: 42, comm: "nginx: worker (a)", threads: 3, rssPages: 2048, ticks: 10))
        XCTAssertEqual(f.ps?[42]?.user, "www-data")
        XCTAssertEqual(f.ps?[42]?.args, "nginx: worker process")
        XCTAssertNil(MonitorParser.parseFrame("@stat\ncpu 1 2 3 4\n").ps, "no @ps section → keep the cached commands")
    }

    @MainActor func testMonitorIngestComputesRates() {
        let m = MonitorModel(target: SSHTarget(host: "h"))
        m.ingest(MonitorParser.parseFrame(Self.frameText(cpu: [100, 0, 100, 700, 100, 0, 0, 0], core0: [50, 0, 50, 350, 50, 0, 0, 0],
                                                         core1: [50, 0, 50, 350, 50, 0, 0, 0], rx: 1000, tx: 500, ticks: 10, ps: true)))
        XCTAssertTrue(m.cpuHistory.isEmpty, "the first frame is only a baseline")
        // +200 ticks total: core0 fully busy (+100 busy), core1 idle (+100 idle) → 50 % overall.
        m.ingest(MonitorParser.parseFrame(Self.frameText(cpu: [200, 0, 100, 800, 100, 0, 0, 0], core0: [150, 0, 50, 350, 50, 0, 0, 0],
                                                         core1: [50, 0, 50, 450, 50, 0, 0, 0], rx: 5096, tx: 2548, ticks: 60, ps: false)),
                 interval: 2)
        XCTAssertEqual(m.cpuTotal, 0.5, accuracy: 0.001)
        XCTAssertEqual(m.cores.count, 2)
        XCTAssertEqual(m.cores[0], 1, accuracy: 0.001); XCTAssertEqual(m.cores[1], 0, accuracy: 0.001)
        XCTAssertEqual(m.netName, "eth0", "loopback is never the shown interface")
        XCTAssertEqual(m.rxRate, 2048); XCTAssertEqual(m.txRate, 1024)
        // nginx used 50 ticks while one core had 100 → 50 % of a core.
        let nginx = m.procs.first { $0.pid == 42 }!
        XCTAssertEqual(nginx.cpu, 50, accuracy: 0.001)
        XCTAssertEqual(nginx.user, "www-data")
        XCTAssertEqual(nginx.command, "nginx: worker process", "commands from the last @ps round are kept")
        XCTAssertEqual(nginx.memBytes, 2048 * 4096)
        XCTAssertEqual(m.procs.first?.pid, 42, "sorted by CPU")
        XCTAssertEqual(m.memHistory["used"]?.last ?? 0, 0.75, accuracy: 0.001)
        XCTAssertEqual(m.state, .live)
    }

    /// The real remote script, run with sh against fake /proc files for two rounds.
    func testMonitorRemoteScriptRuns() throws {
        let fm = FileManager.default
        let proc = fm.temporaryDirectory.appendingPathComponent("fakeproc-\(UUID().uuidString)")
        for dir in ["net", "42"] { try fm.createDirectory(at: proc.appendingPathComponent(dir), withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: proc) }
        func put(_ path: String, _ text: String) throws {
            try text.write(to: proc.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        try put("cpuinfo", "processor\t: 0\nmodel name\t: Test CPU 9000\nprocessor\t: 1\n")
        try put("stat", "cpu  1 2 3 4 5 6 7 8\ncpu0 1 1 1 2\ncpu1 0 1 2 2\nintr 1 2 3\n")
        try put("meminfo", "MemTotal: 8000000 kB\nMemFree: 1 kB\nMemAvailable: 2 kB\nHugePages_Total: 0\n")
        try put("loadavg", "0.10 0.20 0.30 1/100 4242\n")
        try put("uptime", "100.50 200.00\n")
        try put("net/dev", "Inter-|   Receive\n face |bytes\n  eth0: 10 1 0 0 0 0 0 0 20 1 0 0 0 0 0 0\n")
        try put("42/stat", "42 (sh) S 1 42 42 0 -1 0 0 0 0 0 5 6 0 0 20 0 1 0 1 1 7 0 0\n")

        let script = MonitorParser.script
            .replacingOccurrences(of: "/proc/", with: proc.path + "/")
            .replacingOccurrences(of: "while :; do", with: "while [ $i -lt 2 ]; do")
            .replacingOccurrences(of: "sleep \(MonitorParser.interval)", with: "true")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run()
        // Read before waiting: ps output can exceed the pipe buffer and would block the script forever.
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()

        let parts = text.components(separatedBy: "@info\n")
        XCTAssertEqual(parts.count, 2)
        let info = MonitorParser.parseInfo(parts[0])
        XCTAssertEqual(info.model, "Test CPU 9000"); XCTAssertEqual(info.cores, 2)
        let frames = parts[1].components(separatedBy: "@end\n").filter { !$0.isEmpty }.map(MonitorParser.parseFrame)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].cpus.count, 3)
        XCTAssertEqual(frames[0].procs, [ProcStat(pid: 42, comm: "sh", threads: 1, rssPages: 7, ticks: 11)])
        XCTAssertEqual(frames[0].net.first?.rx, 10)
        XCTAssertEqual(frames[0].load, [0.10, 0.20, 0.30]); XCTAssertEqual(frames[0].uptime, 100.5)
        XCTAssertNotNil(frames[0].ps, "round 0 lists commands"); XCTAssertNil(frames[1].ps)

        // What actually goes over ssh decodes back to the same script.
        let b64 = MonitorParser.remoteCommand.split(separator: " ")[1]
        XCTAssertEqual(String(decoding: Data(base64Encoded: String(b64))!, as: UTF8.self), MonitorParser.script)
        XCTAssertTrue(MonitorParser.remoteCommand.hasSuffix("| base64 -d | sh"))
    }
}
