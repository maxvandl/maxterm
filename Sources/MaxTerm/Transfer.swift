import Foundation
import SwiftTerm

/// One parsed scp progress line (OpenSSH progressmeter.c):
/// `name   45%   12MB   3.2MB/s   00:05 ETA`
struct ScpProgressLine: Equatable {
    var file: String
    var percent: Int
    var transferred: Int64
    var rate: String
    var eta: String

    private static let regex = try! NSRegularExpression(
        pattern: #"^\s*(.*?)\s+(\d{1,3})%\s+(\d+(?:\.\d+)?)\s?([KMGTP]?)B?\s+(- stalled -|\S*?/s)\s*(\S*)"#)

    static func parse(_ line: String) -> ScpProgressLine? {
        let ns = line as NSString
        guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func g(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
        guard !g(1).isEmpty, let pct = Int(g(2)), let amount = Double(g(3)) else { return nil }
        let power = ["", "K", "M", "G", "T", "P"].firstIndex(of: g(4)) ?? 0
        return ScpProgressLine(file: g(1), percent: min(100, pct),
                               transferred: Int64(amount * pow(1024, Double(power))),
                               rate: g(5), eta: g(6) == "ETA" ? "" : g(6))
    }
}

/// Runs scp in a pseudo-terminal (scp prints its progress meter only to a tty) and publishes progress.
@MainActor final class ScpTransfer: NSObject, ObservableObject, @preconcurrency LocalProcessDelegate {
    @Published private(set) var running = false
    @Published private(set) var title = ""
    @Published private(set) var file = ""
    @Published private(set) var filePercent = 0
    @Published private(set) var rate = ""
    @Published private(set) var eta = ""
    @Published private(set) var filesDone = 0
    @Published private(set) var totalBytes: Int64?
    @Published private(set) var doneBytes: Int64 = 0       // finished files
    @Published private(set) var currentBytes: Int64 = 0    // bytes of the file in flight

    /// 0…1 across the whole transfer, when the total size is known.
    var overall: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(doneBytes + currentBytes) / Double(totalBytes))
    }

    private var process: LocalProcess?
    private var buffer = ""
    private var tail: [String] = []                          // last non-progress lines, for error messages
    private var finish: CheckedContinuation<(code: Int32?, output: String), Never>?

    /// Runs `scp args`; returns the exit code (nil when killed) and its last non-progress output.
    func run(_ args: [String], title: String, totalBytes: Int64?,
             executable: String = "/usr/bin/scp") async -> (code: Int32?, output: String) {
        guard !running else { return (nil, "Another transfer is running") }
        self.title = title
        self.totalBytes = totalBytes
        file = ""; filePercent = 0; rate = ""; eta = ""
        filesDone = 0; doneBytes = 0; currentBytes = 0
        buffer = ""; tail = []
        running = true
        let env = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        return await withCheckedContinuation { cont in
            finish = cont
            let p = LocalProcess(delegate: self, dispatchQueue: .main)
            process = p
            p.startProcess(executable: executable, args: args, environment: env)
        }
    }

    func cancel() { process?.terminate() }

    // MARK: LocalProcessDelegate (main queue)

    func dataReceived(slice: ArraySlice<UInt8>) {
        buffer += String(decoding: slice, as: UTF8.self)
        // The meter redraws with \r; errors end with \n.
        var parts = buffer.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        buffer = parts.removeLast()
        for part in parts where !part.trimmingCharacters(in: .whitespaces).isEmpty { consume(part) }
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        if !buffer.isEmpty { consume(buffer); buffer = "" }
        if exitCode == 0, !file.isEmpty {
            filesDone += 1; doneBytes += currentBytes; currentBytes = 0; filePercent = 100
        }
        running = false
        process = nil
        finish?.resume(returning: (exitCode, tail.joined(separator: "\n")))
        finish = nil
    }

    func getWindowSize() -> winsize { winsize(ws_row: 24, ws_col: 250, ws_xpixel: 0, ws_ypixel: 0) }

    private func consume(_ line: String) {
        guard let p = ScpProgressLine.parse(line) else {
            tail = Array((tail + [line.trimmingCharacters(in: .whitespaces)]).suffix(3))
            return
        }
        if p.file != file {
            if !file.isEmpty { filesDone += 1; doneBytes += currentBytes }
            file = p.file
        }
        filePercent = p.percent
        currentBytes = p.transferred
        rate = p.rate
        eta = p.eta
    }
}

// MARK: - Sizes for the overall progress bar

enum TransferSize {
    /// Total bytes of local files and folders.
    static func local(_ paths: [String]) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for path in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                total += (try? fm.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
                continue
            }
            let e = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
            while let url = e?.nextObject() as? URL {
                let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
            }
        }
        return total
    }

    /// Total bytes of remote paths via `du -sk` (works with GNU and BSD du); nil when it fails.
    static func remote(_ paths: [String], target: SSHTarget) async -> Int64? {
        let cmd = "du -sk -- " + paths.map(shellQuote).joined(separator: " ")
        let r = await runProcess("/usr/bin/ssh", FilerModel.sshBase + target.sshArgs + [cmd])
        guard r.code == 0 else { return nil }
        let kb = r.out.split(separator: "\n").compactMap { Int64($0.split(separator: "\t").first ?? "") }
        return kb.isEmpty ? nil : kb.reduce(0, +) * 1024
    }
}
