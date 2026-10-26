import XCTest
import SwiftUI
@testable import MaxTerm

final class RenderPreview: MaxTermTestCase {
    @MainActor func testRenderBtopPreview() throws {
        guard let out = ProcessInfo.processInfo.environment["PREVIEW_OUT"] else { throw XCTSkip("preview only") }
        let m = MonitorModel(target: SSHTarget(host: "emailengine-01"))
        m.receive("model name\t: AMD EPYC-Rome Processor\ncores 8\nhost emailengine-01\nip 157.0.0.1\n@info\n")
        var core = [UInt64](repeating: 0, count: 8), idle = [UInt64](repeating: 0, count: 8)
        var rx: UInt64 = 10_000_000_000, tx: UInt64 = 2_000_000_000
        var ticks: [Int: UInt64] = [:]
        let names = ["postgres", "node", "nginx", "dockerd", "containerd", "redis-server", "systemd", "sshd", "cron", "rsyslogd"]
        for step in 0..<160 {
            var stat = ""
            var tot: UInt64 = 0, idl: UInt64 = 0
            for c in 0..<8 {
                let busy = UInt64(max(2, min(98, 30 + 25 * sin(Double(step + c * 7) / 6) + Double((step * (c + 3)) % 17))))
                core[c] += busy; idle[c] += 100 - busy
                tot += core[c] + idle[c]; idl += idle[c]
            }
            stat += "cpu  \(tot - idl) 0 0 \(idl) 0 0 0 0\n"
            for c in 0..<8 { stat += "cpu\(c) \(core[c]) 0 0 \(idle[c]) 0 0 0 0\n" }
            rx += UInt64(200_000 + 150_000 * (1 + sin(Double(step) / 4))); tx += UInt64(60_000 + 50_000 * (1 + cos(Double(step) / 5)))
            var pstat = ""
            for (i, n) in names.enumerated() {
                let pid = 1000 + i * 137
                ticks[pid, default: 0] += UInt64(max(0, 80 - i * 9 + (step % 5)))
                pstat += "\(pid) (\(n)) S 1 1 1 0 -1 0 0 0 0 0 \(ticks[pid]!) 0 0 0 20 0 \(4 + i) 0 1 1 \(40000 - i * 3000) 0 0\n"
            }
            let ps = step == 0 ? "@ps\n" + names.enumerated().map { i, n in "\(1000 + i * 137) \(i % 3 == 0 ? "root" : "www-data") /usr/bin/\(n) --config /etc/\(n)/\(n).conf --workers 4" }.joined(separator: "\n") + "\n" : ""
            let text = """
            @stat
            \(stat)@mem
            MemTotal: 16000000 kB
            MemFree: \(3000000 + step * 1000) kB
            MemAvailable: \(7000000 - step * 2000) kB
            Buffers: 200000 kB
            Cached: \(3800000 + step * 500) kB
            SwapTotal: 2097152 kB
            SwapFree: 1500000 kB
            @load
            1.52 1.31 1.20 3/512 99999
            \(331502 + step * 2).17 1251231.55
            @net
              eth0: \(rx) 1 0 0 0 0 0 0 \(tx) 1 0 0 0 0 0 0
            @df
            /dev/sda1 61255492 21000000 40255492 35% /
            /dev/sdb1 515928320 380000000 135928320 74% /var/lib/docker
            /dev/sda15 106858 6186 100672 6% /boot/efi
            @pstat
            \(pstat)\(ps)@end

            """
            m.receive(text)
        }
        let view = MonitorView(name: "emailengine-01", model: m)
            .frame(width: 1400, height: 820)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 1400, height: 820)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
    }
}
