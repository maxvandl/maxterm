import SwiftUI

// btop-style host monitor: framed panels with numbered titles cut into the border, dot graphs,
// per-core meters and a process table. Data comes from MonitorModel (Monitor.swift).

enum Btop {
    static let bg = Color(hex: 0x0b1724)
    static let border = Color(hex: 0x2a5a86)
    static let title = Color(hex: 0x7fd4ff)
    static let number = Color(hex: 0xff9f43)
    static let text = Color(hex: 0xc9dcef)
    static let dim = Color(hex: 0x5b7590)
    static let faint = Color(hex: 0x1c3047)
    /// Low → high load, used for CPU dots and meters.
    static let gradient = [Color(hex: 0x3f9bd9), Color(hex: 0x6fd0e8), Color(hex: 0xe6c35c), Color(hex: 0xe8603c)]
    static let memory = Color(hex: 0xe0913a)
    static let download = Color(hex: 0x3987e5)           // validated pair (dataviz slots 1–2, dark)
    static let upload = Color(hex: 0xd95926)

    static func font(_ size: CGFloat = 11, bold: Bool = false) -> Font {
        Theme.font(size).weight(bold ? .semibold : .regular)
    }

    static func heat(_ v: Double) -> Color {
        let x = max(0, min(1, v)) * Double(gradient.count - 1)
        return gradient[min(gradient.count - 1, Int(x.rounded()))]
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: opacity)
    }
}

// MARK: - Building blocks

/// A rounded frame whose title (with btop's superscript panel number) sits in the top border.
struct BtopPanel<Content: View>: View {
    var number: Int?
    let title: String
    var trailing: String?
    @ViewBuilder let content: () -> Content

    private static func superscript(_ n: Int) -> String {
        let map: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹"]
        return String(String(n).map { map[$0] ?? $0 })
    }

    var body: some View {
        content()
            .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Btop.border, lineWidth: 1))
            .overlay(alignment: .topLeading) {
                HStack(spacing: 0) {
                    if let number { Text(Self.superscript(number)).foregroundStyle(Btop.number) }
                    Text(title).foregroundStyle(Btop.title)
                }
                .font(Btop.font(12, bold: true))
                .padding(.horizontal, 3).background(Btop.bg)
                .offset(x: 12, y: -8)
            }
            .overlay(alignment: .topTrailing) {
                if let trailing {
                    Text(trailing).font(Btop.font(11)).foregroundStyle(Btop.title)
                        .padding(.horizontal, 3).background(Btop.bg).offset(x: -12, y: -7)
                }
            }
    }
}

/// History drawn as columns of dots, newest on the right (btop's braille graphs).
struct DotGraph: View {
    let values: [Double]               // 0…1
    var color: ((Double) -> Color)? = nil
    var fixedColor: Color = Btop.title
    var mirrored = false               // grow downward from the top (upload half of the net graph)
    var step: CGFloat = 3

    var body: some View {
        Canvas { ctx, size in
            let cols = Int(size.width / step), rows = Int(size.height / step)
            guard cols > 0, rows > 0 else { return }
            let visible = values.suffix(cols)
            let start = cols - visible.count
            for (i, v) in visible.enumerated() {
                let filled = Int((max(0, min(1, v)) * Double(rows)).rounded(.up))
                guard filled > 0 else { continue }
                let x = CGFloat(start + i) * step
                for r in 0..<filled {
                    let level = Double(r + 1) / Double(rows)
                    let y = mirrored ? CGFloat(r) * step : size.height - CGFloat(r + 1) * step
                    let c = color?(level) ?? fixedColor
                    ctx.fill(Path(ellipseIn: CGRect(x: x + 0.5, y: y + 0.5, width: step - 1.2, height: step - 1.2)), with: .color(c))
                }
            }
        }
    }
}

/// A horizontal row of dots, the filled part colored (btop core meters).
struct DotMeter: View {
    let value: Double
    var color: Color? = nil
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 4, n = Int(size.width / step)
            let filled = Int((max(0, min(1, value)) * Double(n)).rounded())
            for i in 0..<n {
                let rect = CGRect(x: CGFloat(i) * step, y: size.height / 2 - 1.5, width: 3, height: 3)
                ctx.fill(Path(ellipseIn: rect), with: .color(i < filled ? (color ?? Btop.heat(Double(i) / Double(n))) : Btop.faint))
            }
        }
        .frame(height: 8)
    }
}

/// Solid bar meter (disk and swap usage).
struct BarMeter: View {
    let value: Double
    var color: Color = Btop.memory
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1).fill(Btop.faint)
                RoundedRectangle(cornerRadius: 1).fill(color).frame(width: g.size.width * max(0, min(1, value)))
            }
        }
        .frame(height: 6)
    }
}

// MARK: - Monitor tab

struct MonitorView: View {
    let name: String
    @StateObject private var model: MonitorModel
    private let connects: Bool

    init(name: String, target: SSHTarget) {
        self.name = name
        _model = StateObject(wrappedValue: MonitorModel(target: target))
        connects = true
    }

    /// Shows an already filled model without opening a connection (previews and tests).
    init(name: String, model: MonitorModel) {
        self.name = name
        _model = StateObject(wrappedValue: model)
        connects = false
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    cpuPanel
                    memPanel
                }
                .frame(height: max(170, geo.size.height * 0.36))
                HStack(spacing: 10) {
                    VStack(spacing: 10) {
                        diskPanel
                        netPanel.frame(height: max(150, geo.size.height * 0.30))
                    }
                    .frame(width: max(420, geo.size.width * 0.45))
                    procPanel
                }
            }
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 8)
        }
        .background(Btop.bg)
        .onAppear { if connects { model.start() } }
        .onDisappear { if connects { model.stop() } }
    }

    // MARK: cpu

    private var cpuPanel: some View {
        BtopPanel(number: 1, title: "cpu", trailing: Date().formatted(date: .omitted, time: .standard)) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    DotGraph(values: model.cpuHistory, color: { Btop.heat($0) })
                    HStack {
                        Text(model.uptime > 0 ? Units.uptime(model.uptime) : "").foregroundStyle(Btop.dim)
                        Spacer()
                        statusLine
                    }
                    .font(Btop.font(11))
                }
                coreBox.frame(width: coreBoxWidth)
            }
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch model.state {
        case .connecting: Text("connecting to \(model.target.destination)…").foregroundStyle(Btop.dim)
        case .live:
            // The tab already carries the session name; show the host (and the address when it differs).
            let host = model.info.hostname.isEmpty ? model.target.host : model.info.hostname
            Text(host == model.target.host ? host : "\(host) · \(model.target.host)").foregroundStyle(Btop.dim)
        case .stopped(let why):
            HStack(spacing: 8) {
                Text(why).foregroundStyle(Btop.upload).lineLimit(1)
                Button("Reconnect") { model.restart() }.buttonStyle(.plain).foregroundStyle(Btop.title)
            }
        }
    }

    /// Two core columns; labels from C10 up need a little more room.
    private var coreBoxWidth: CGFloat { model.cores.count > 10 ? 300 : 240 }

    private var coreBox: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(model.info.model.isEmpty ? "CPU" : model.info.model).foregroundStyle(Btop.title).lineLimit(1)
                Spacer()
                Text(model.info.cores > 0 ? "\(model.info.cores) cores" : "").foregroundStyle(Btop.dim)
            }
            HStack(spacing: 6) {
                Text("CPU").foregroundStyle(Btop.text).frame(width: 28, alignment: .leading)
                DotMeter(value: model.cpuTotal)
                Text("\(Int((model.cpuTotal * 100).rounded()))%").foregroundStyle(Btop.text).frame(width: 36, alignment: .trailing)
            }
            let half = (model.cores.count + 1) / 2
            HStack(alignment: .top, spacing: 10) {
                coreColumn(Array(model.cores.prefix(half).enumerated()))
                if model.cores.count > 1 {
                    coreColumn(Array(model.cores.enumerated().dropFirst(half)))
                }
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Text("Load avg: " + model.load.map { String(format: "%.2f", $0) }.joined(separator: " ")).foregroundStyle(Btop.text)
            }
        }
        .font(Btop.font(11))
        .padding(6)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Btop.border, lineWidth: 1))
    }

    private func coreColumn(_ items: [(offset: Int, element: Double)]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(items.prefix(16), id: \.offset) { i, v in
                HStack(spacing: 4) {
                    Text("C\(i)").foregroundStyle(Btop.text).frame(width: 26, alignment: .leading)
                    DotMeter(value: v)
                    Text("\(Int((v * 100).rounded()))%").foregroundStyle(Btop.text).frame(width: 34, alignment: .trailing)
                }
            }
            if items.count > 16 { Text("+\(items.count - 16) more").foregroundStyle(Btop.dim) }
        }
    }

    // MARK: mem

    private var memPanel: some View {
        let total = model.mem["MemTotal"] ?? 0
        let used = (model.memHistory["used"] ?? []).last ?? 0
        return BtopPanel(number: 2, title: "mem", trailing: total > 0 ? Units.bytes(Double(total) * 1024) : nil) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    DotGraph(values: model.memHistory["used"] ?? [], fixedColor: Btop.memory)
                    HStack {
                        Text("used \(Int((used * 100).rounded()))%").foregroundStyle(Btop.dim)
                        Spacer()
                    }
                    .font(Btop.font(11))
                }
                memBox.frame(width: 250)
            }
        }
    }

    private var memBox: some View {
        let total = model.mem["MemTotal"] ?? 0
        let avail = model.mem["MemAvailable"] ?? 0
        let cached = (model.mem["Cached"] ?? 0) + (model.mem["Buffers"] ?? 0)
        let free = model.mem["MemFree"] ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            memValue("Total:", total, total, meter: false)
            memValue("Used:", total - min(avail, total), total)
            memValue("Available:", avail, total)
            memValue("Cached:", cached, total)
            memValue("Free:", free, total)
            if let st = model.mem["SwapTotal"], st > 0 {
                let swapUsed = st - min(model.mem["SwapFree"] ?? 0, st)
                memValue("Swap:", swapUsed, st)
            }
            Spacer(minLength: 0)
        }
        .font(Btop.font(11))
        .padding(6)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Btop.border, lineWidth: 1))
    }

    private func memValue(_ label: String, _ kb: UInt64, _ total: UInt64, meter: Bool = true) -> some View {
        let fraction = total > 0 ? Double(kb) / Double(total) : 0
        return VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(label).foregroundStyle(Btop.text)
                if meter { Text("\(Int((fraction * 100).rounded()))%").foregroundStyle(Btop.dim) }
                Spacer()
                Text(Units.bytes(Double(kb) * 1024)).foregroundStyle(Btop.text)
            }
            if meter { DotMeter(value: fraction, color: Btop.memory) }
        }
    }

    // MARK: disks

    private var diskPanel: some View {
        BtopPanel(title: "disks") {
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(model.disks) { d in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack {
                                Text(d.label).foregroundStyle(Btop.text).bold().lineLimit(1)
                                Spacer()
                                Text(Units.bytes(Double(d.totalKB) * 1024)).foregroundStyle(Btop.text)
                            }
                            HStack(spacing: 6) {
                                Text("Used: \(Int((d.fraction * 100).rounded()))%").foregroundStyle(Btop.dim)
                                    .frame(width: 78, alignment: .leading)
                                BarMeter(value: d.fraction, color: Btop.heat(d.fraction))
                                Text(Units.bytes(Double(d.usedKB) * 1024)).foregroundStyle(Btop.text)
                                    .frame(width: 70, alignment: .trailing)
                            }
                        }
                        .help(d.mount + " (" + d.filesystem + ")")
                    }
                }
            }
            .font(Btop.font(11))
        }
    }

    // MARK: net

    private var netPanel: some View {
        let top = max(model.rxTop, model.txTop, 1024)
        return BtopPanel(number: 3, title: "net", trailing: [model.netName, model.info.ip].filter { !$0.isEmpty }.joined(separator: " · ")) {
            HStack(spacing: 10) {
                VStack(spacing: 0) {
                    DotGraph(values: model.rxHistory.map { $0 / top }, fixedColor: Btop.download)
                    Rectangle().fill(Btop.faint).frame(height: 1)
                    DotGraph(values: model.txHistory.map { $0 / top }, fixedColor: Btop.upload, mirrored: true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("download").foregroundStyle(Btop.title)
                    Text("▼ " + Units.rate(model.rxRate)).foregroundStyle(Btop.text)
                    Text("▼ Top: " + Units.rate(model.rxTop)).foregroundStyle(Btop.dim)
                    Text("▼ Total: " + Units.bytes(Double(model.rxTotal))).foregroundStyle(Btop.dim)
                    Spacer(minLength: 6)
                    Text("▲ " + Units.rate(model.txRate)).foregroundStyle(Btop.text)
                    Text("▲ Top: " + Units.rate(model.txTop)).foregroundStyle(Btop.dim)
                    Text("▲ Total: " + Units.bytes(Double(model.txTotal))).foregroundStyle(Btop.dim)
                    Text("upload").foregroundStyle(Btop.title)
                }
                .font(Btop.font(11))
                .padding(6)
                .frame(width: 180)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Btop.border, lineWidth: 1))
            }
        }
    }

    // MARK: proc

    private var procPanel: some View {
        BtopPanel(number: 4, title: "proc", trailing: "\(min(model.procs.count, model.procCount))/\(model.procCount)") {
            VStack(spacing: 2) {
                procHeader
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(model.procs) { p in procRow(p) }
                    }
                }
            }
            .font(Btop.font(11))
        }
    }

    private var procHeader: some View {
        HStack(spacing: 6) {
            Text("Pid:").frame(width: 56, alignment: .trailing)
            Text("Program:").frame(width: 110, alignment: .leading)
            Text("Command:").frame(maxWidth: .infinity, alignment: .leading)
            Text("Threads:").frame(width: 58, alignment: .trailing)
            Text("User:").frame(width: 70, alignment: .leading)
            Text("MemB").frame(width: 48, alignment: .trailing)
            Text("Cpu%").frame(width: 90, alignment: .trailing)
        }
        .foregroundStyle(Btop.text).bold()
    }

    private func procRow(_ p: ProcRow) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: String(p.pid)).foregroundStyle(Btop.text).frame(width: 56, alignment: .trailing)   // no locale grouping
            Text(p.program).foregroundStyle(Btop.title).lineLimit(1).frame(width: 110, alignment: .leading)
            Text(p.command).foregroundStyle(Btop.text).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: String(p.threads)).foregroundStyle(Btop.text).frame(width: 58, alignment: .trailing)
            Text(p.user).foregroundStyle(Btop.text).lineLimit(1).frame(width: 70, alignment: .leading)
            Text(Units.bytes(Double(p.memBytes), short: true)).foregroundStyle(Btop.text).frame(width: 48, alignment: .trailing)
            HStack(spacing: 4) {
                DotMeter(value: p.cpu / 100).frame(width: 40)
                Text(String(format: "%.1f", p.cpu)).foregroundStyle(p.cpu >= 1 ? Btop.text : Btop.dim)
                    .frame(width: 42, alignment: .trailing)
            }
            .frame(width: 90, alignment: .trailing)
        }
        .opacity(p.cpu > 0.05 ? 1 : 0.6)
    }
}
