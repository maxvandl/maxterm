import XCTest
@testable import MaxTerm

/// Throughput of a real pty process into an on-screen terminal. Run with `MAXTERM_BENCH=1 swift test --filter TerminalBenchmark`.
final class TerminalBenchmark: MaxTermTestCase {
    @MainActor func testOutputThroughput() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MAXTERM_BENCH"] == "1", "set MAXTERM_BENCH=1")
        final class Probe: PtyTerminalViewDelegate {
            var done = false
            func sizeChanged(source: PtyTerminalView, newCols: Int, newRows: Int) {}
            func setTerminalTitle(source: PtyTerminalView, title: String) {}
            func hostCurrentDirectoryUpdate(source: PtyTerminalView, directory: String?) {}
            func processTerminated(source: PtyTerminalView, exitCode: Int32?) { done = true }
            func restartRequested(source: PtyTerminalView) {}
        }
        for (metal, highlight) in [(false, false), (false, true), (true, false), (true, true)] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
            let view = PtyTerminalView(frame: window.contentView!.bounds)
            view.wantsMetal = metal
            view.highlighter.enabled = highlight
            view.highlighter.color = { _ in .red }
            window.contentView!.addSubview(view)
            window.orderFront(nil)
            let probe = Probe()
            view.processDelegate = probe
            let start = Date()
            view.startProcess(executable: "/usr/bin/seq", args: ["-f", "line %g error 10.0.0.1 2026-10-27 \"quoted\" --flag", "1", "300000"],
                              environment: Session(kind: .local).environment, currentDirectory: nil)
            while !probe.done, Date().timeIntervalSince(start) < 120 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            let t = Date().timeIntervalSince(start)
            print(String(format: "BENCH metal=%@ highlight=%@ metalActive=%@ %.2fs", "\(metal)", "\(highlight)", "\(view.isUsingMetalRenderer)", t))
            window.orderOut(nil)
        }
    }
}
