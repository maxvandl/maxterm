import SwiftUI
import Charts

// CPU / memory monitor tab for an SSH host. One long-lived ssh connection runs a loop on the host that
// prints /proc/stat, /proc/meminfo and /proc/loadavg every 2 seconds (Linux hosts).

struct MonitorSample: Identifiable, Equatable {
    var id: Date { time }
    let time: Date
    let cpu: Double          // 0…100
    let memory: Double       // 0…100
}

/// One block of the remote loop's output, between "---" separators.
struct ProcSnapshot: Equatable {
    var cpuTotal: UInt64 = 0
    var cpuIdle: UInt64 = 0
    var memTotalKB: UInt64 = 0
    var memAvailableKB: UInt64 = 0
    var swapTotalKB: UInt64 = 0
    var swapFreeKB: UInt64 = 0
    var load: [Double] = []

    var valid: Bool { cpuTotal > 0 && memTotalKB > 0 }

    static func parse(_ block: String) -> ProcSnapshot {
        var s = ProcSnapshot()
        for line in block.split(separator: "\n") {
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let key = f.first else { continue }
            switch key {
            case "cpu":
                // user nice system idle iowait irq softirq steal (guest time is already inside user/nice)
                let v = f.dropFirst().prefix(8).compactMap { UInt64($0) }
                guard v.count >= 4 else { continue }
                s.cpuTotal = v.reduce(0, +)
                s.cpuIdle = v[3] + (v.count > 4 ? v[4] : 0)
            case "MemTotal:": s.memTotalKB = f.count > 1 ? UInt64(f[1]) ?? 0 : 0
            case "MemAvailable:": s.memAvailableKB = f.count > 1 ? UInt64(f[1]) ?? 0 : 0
            case "SwapTotal:": s.swapTotalKB = f.count > 1 ? UInt64(f[1]) ?? 0 : 0
            case "SwapFree:": s.swapFreeKB = f.count > 1 ? UInt64(f[1]) ?? 0 : 0
            default:
                // /proc/loadavg: "0.52 0.58 0.59 1/389 12345"
                if f.count >= 3, f[3...].first?.contains("/") == true, let a = Double(f[0]), let b = Double(f[1]), let c = Double(f[2]) {
                    s.load = [a, b, c]
                }
            }
        }
        return s
    }

    /// CPU busy percentage between two snapshots.
    static func cpuPercent(from a: ProcSnapshot, to b: ProcSnapshot) -> Double? {
        guard b.cpuTotal > a.cpuTotal, b.cpuIdle >= a.cpuIdle else { return nil }
        let total = Double(b.cpuTotal - a.cpuTotal), idle = Double(b.cpuIdle - a.cpuIdle)
        return max(0, min(100, (1 - idle / total) * 100))
    }
}

@MainActor final class MonitorModel: ObservableObject {
    enum State: Equatable { case connecting, live, stopped(String) }

    @Published private(set) var samples: [MonitorSample] = []
    @Published private(set) var latest = ProcSnapshot()
    @Published private(set) var state: State = .connecting

    static let interval = 2
    static let window = 150                     // samples kept: 5 minutes at 2 s
    /// Runs under sh on the host, whatever the login shell is.
    static let remoteScript = "exec sh -c \"while :; do head -n1 /proc/stat; grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree):' /proc/meminfo; cat /proc/loadavg; echo ---; sleep \(interval); done\""

    let target: SSHTarget
    private var process: Process?
    private var buffer = ""
    private var stderrText = ""
    private var previous: ProcSnapshot?

    init(target: SSHTarget) { self.target = target }

    func start() {
        guard process == nil else { return }
        state = .connecting
        buffer = ""; stderrText = ""; previous = nil
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = FilerModel.sshBase + ["-o", "ServerAliveInterval=15", "-T"] + target.sshArgs + [Self.remoteScript]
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
            Task { @MainActor in self?.stderrText += text }
        }
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            let code = proc.terminationStatus
            Task { @MainActor in self?.finished(code) }
        }
        do { try p.run(); process = p } catch { state = .stopped(error.localizedDescription) }
    }

    func stop() {
        process?.terminate()
        process = nil
    }

    func restart() { stop(); start() }

    private func receive(_ text: String) {
        buffer += text
        while let r = buffer.range(of: "---\n") {
            let block = String(buffer[..<r.lowerBound])
            buffer.removeSubrange(..<r.upperBound)
            ingest(ProcSnapshot.parse(block))
        }
        if buffer.count > 64 * 1024 { buffer = "" }          // never grow without bound on odd output
    }

    func ingest(_ snap: ProcSnapshot, at time: Date = Date()) {
        guard snap.valid else { return }
        defer { previous = snap; latest = snap }
        guard let prev = previous, let cpu = ProcSnapshot.cpuPercent(from: prev, to: snap) else { return }
        let used = Double(snap.memTotalKB - min(snap.memAvailableKB, snap.memTotalKB))
        samples.append(MonitorSample(time: time, cpu: cpu, memory: used / Double(snap.memTotalKB) * 100))
        if samples.count > Self.window { samples.removeFirst(samples.count - Self.window) }
        state = .live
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

// MARK: - View

struct MonitorView: View {
    let name: String
    @StateObject private var model: MonitorModel
    @ObservedObject private var tm = ThemeManager.shared

    /// Validated for the dark surface (dataviz palette slots 1–2, CVD ΔE 26.8).
    static let cpuColor = Color(red: 0x39 / 255, green: 0x87 / 255, blue: 0xe5 / 255)
    static let memoryColor = Color(red: 0xd9 / 255, green: 0x59 / 255, blue: 0x26 / 255)

    init(name: String, target: SSHTarget) {
        self.name = name
        _model = StateObject(wrappedValue: MonitorModel(target: target))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            MetricChart(title: "CPU", unit: "busy", color: Self.cpuColor, samples: model.samples, value: \.cpu,
                        detail: model.latest.load.isEmpty ? nil
                            : "load " + model.latest.load.map { String(format: "%.2f", $0) }.joined(separator: " · "))
            MetricChart(title: "Memory", unit: "used", color: Self.memoryColor, samples: model.samples, value: \.memory,
                        detail: memoryDetail)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: tm.current.background))
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(stateColor).frame(width: 8, height: 8)
            Text(name).font(Theme.font(13)).foregroundStyle(Theme.fg)
            Text(model.target.destination).font(Theme.font(12)).foregroundStyle(Theme.muted)
            Spacer()
            switch model.state {
            case .connecting: Text("Connecting…").font(Theme.font(12)).foregroundStyle(Theme.muted)
            case .live: Text("every \(MonitorModel.interval) s · last 5 min").font(Theme.font(12)).foregroundStyle(Theme.muted)
            case .stopped(let why):
                Text(why).font(Theme.font(12)).foregroundStyle(Theme.error).lineLimit(2)
                Button("Reconnect") { model.restart() }
            }
        }
    }

    private var stateColor: Color {
        switch model.state { case .live: return .green; case .connecting: return Theme.muted; case .stopped: return .red }
    }

    private var memoryDetail: String? {
        let s = model.latest
        guard s.memTotalKB > 0 else { return nil }
        func gb(_ kb: UInt64) -> String { String(format: "%.1f GB", Double(kb) / 1_048_576) }
        var parts = ["\(gb(s.memTotalKB - min(s.memAvailableKB, s.memTotalKB))) of \(gb(s.memTotalKB))"]
        if s.swapTotalKB > 0 { parts.append("swap \(gb(s.swapTotalKB - min(s.swapFreeKB, s.swapTotalKB))) of \(gb(s.swapTotalKB))") }
        return parts.joined(separator: " · ")
    }
}

/// One metric: title, current value as a large number, then a 0–100 % line with a hover readout.
struct MetricChart: View {
    let title: String
    let unit: String
    let color: Color
    let samples: [MonitorSample]
    let value: KeyPath<MonitorSample, Double>
    let detail: String?
    @State private var hover: MonitorSample?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(Theme.font(12)).foregroundStyle(Theme.muted)
                Text(samples.last.map { "\(Int($0[keyPath: value].rounded()))%" } ?? "–")
                    .font(Theme.font(26)).foregroundStyle(Theme.fg)
                Text(unit).font(Theme.font(12)).foregroundStyle(Theme.muted)
                Spacer()
                if let detail { Text(detail).font(Theme.font(12)).foregroundStyle(Theme.muted) }
            }
            Chart {
                ForEach(samples) { s in
                    AreaMark(x: .value("Time", s.time), y: .value(title, s[keyPath: value]))
                        .foregroundStyle(color.opacity(0.12))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Time", s.time), y: .value(title, s[keyPath: value]))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
                if let h = hover {
                    RuleMark(x: .value("Time", h.time)).foregroundStyle(Theme.muted.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Time", h.time), y: .value(title, h[keyPath: value]))
                        .foregroundStyle(color).symbolSize(70)
                        .annotation(position: .top, alignment: .center, spacing: 6) {
                            Text("\(Int(h[keyPath: value].rounded()))%  ·  \(h.time.formatted(date: .omitted, time: .standard))")
                                .font(Theme.font(11)).foregroundStyle(Theme.fg)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.tab))
                        }
                }
            }
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { v in
                    AxisGridLine().foregroundStyle(Theme.border.opacity(0.5))
                    AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%").font(Theme.font(10)).foregroundStyle(Theme.muted) }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .minute)) { _ in
                    AxisGridLine().foregroundStyle(Theme.border.opacity(0.3))
                    AxisValueLabel(format: .dateTime.hour().minute()).font(Theme.font(10)).foregroundStyle(Theme.muted)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let p):
                                let plot = geo[proxy.plotAreaFrame]
                                guard let date: Date = proxy.value(atX: p.x - plot.minX) else { hover = nil; return }
                                hover = samples.min { abs($0.time.timeIntervalSince(date)) < abs($1.time.timeIntervalSince(date)) }
                            case .ended: hover = nil
                            }
                        }
                }
            }
            .frame(minHeight: 160)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.border.opacity(0.6)))
    }
}
