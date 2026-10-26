import XCTest
import SwiftUI
@testable import MaxTerm

final class TerminalTests: MaxTermTestCase {
    private func tagged(_ s: String) -> String {
        OutputLexer.colorize(s) { scope in
            let tag: CGFloat = ["token.error-token": 1, "token.success-token": 2, "markup.heading": 3,
                                "constant.numeric": 4, "string": 5, "token.info-token": 6, "variable.language": 7,
                                "punctuation.definition.delimiter": 8, "token.warn-token": 9, "token.debug-token": 10][scope] ?? 99
            return NSColor(srgbRed: tag / 255, green: 0, blue: 0, alpha: 1)
        }.replacingOccurrences(of: "\u{1b}[38;2;", with: "<").replacingOccurrences(of: ";0;0m", with: ">")
         .replacingOccurrences(of: "\u{1b}[39m", with: "</>")
    }

    func testLexerRules() {
        XCTAssertEqual(tagged("Connection refused"), "<6>Connection</> <1>refused</>")
        XCTAssertEqual(tagged("ping 10.0.0.1 ok"), "ping <3>10.0.0.1</> <2>ok</>")
        XCTAssertEqual(tagged("at 11:29:05 took 42 ms"), "at <3>11:29:05</> took <4>42</> ms")
        XCTAssertEqual(tagged("say \"hi there\" now"), "say <5>\"hi there\"</> now")
        XCTAssertEqual(tagged("run --verbose"), "run <7>--verbose</>")
        XCTAssertEqual(tagged("addr fe80::1 x"), "addr <3>fe80::1</> x")
        XCTAssertEqual(tagged(" drwx"), " drwx")                              // too short for permissions
        XCTAssertEqual(tagged(" -rw-r--r-- f"),
                       " <8>-</><6>r</><9>w</><8>-</><6>r</><8>-</><8>-</><6>r</><8>-</><8>-</> f")
        XCTAssertEqual(tagged("plain words"), "plain words")
    }

    func testHighlighterStream() {
        let h = OutputHighlighter()
        h.color = { _ in .red }
        func run(_ s: String) -> String { String(decoding: h.process(ArraySlice(Array(s.utf8))), as: UTF8.self) }
        XCTAssertTrue(run("error\r\n").contains("\u{1b}[38;2;"))
        // Program-colored text is left alone until the color is reset.
        XCTAssertEqual(run("\u{1b}[31merror"), "\u{1b}[31merror")
        XCTAssertTrue(run("\u{1b}[0m error").contains("\u{1b}[38;2;"))
        // Alternate screen (vim/top) disables highlighting.
        XCTAssertEqual(run("\u{1b}[?1049herror"), "\u{1b}[?1049herror")
        XCTAssertTrue(run("\u{1b}[?1049l error").contains("\u{1b}[38;2;"))
        // An escape sequence split across chunks is passed through intact.
        XCTAssertEqual(run("\u{1b}[3"), "")
        XCTAssertEqual(run("2mtext"), "\u{1b}[32mtext")
        _ = run("\u{1b}[0m")
        // A UTF-8 character split across chunks survives.
        let bytes = Array("я".utf8)
        XCTAssertEqual(h.process(ArraySlice([bytes[0]])), [])
        XCTAssertEqual(String(decoding: h.process(ArraySlice([bytes[1]])), as: UTF8.self), "я")
        h.enabled = false
        XCTAssertEqual(run("error"), "error")
    }

    /// End to end: a real pty process's output reaches the terminal through the highlighter.
    @MainActor func testProcessOutputPassesThroughHighlighter() {
        final class Probe: PtyTerminalViewDelegate {
            let done: XCTestExpectation
            init(_ done: XCTestExpectation) { self.done = done }
            func sizeChanged(source: PtyTerminalView, newCols: Int, newRows: Int) {}
            func setTerminalTitle(source: PtyTerminalView, title: String) {}
            func hostCurrentDirectoryUpdate(source: PtyTerminalView, directory: String?) {}
            func processTerminated(source: PtyTerminalView, exitCode: Int32?) { done.fulfill() }
            func restartRequested(source: PtyTerminalView) {}
        }
        let view = PtyTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        var scopes: [String] = []
        view.highlighter.color = { scopes.append($0); return .red }
        let probe = Probe(expectation(description: "process exits"))
        view.processDelegate = probe
        view.startProcess(executable: "/bin/echo", args: ["connection refused from 10.0.0.1"],
                          environment: Session(kind: .local).environment, currentDirectory: nil)
        waitForExpectations(timeout: 5)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))   // let the last output batch arrive
        XCTAssertTrue(scopes.contains("token.error-token"), "scopes seen: \(scopes)")
        XCTAssertTrue(scopes.contains("markup.heading"))
        view.selectAll()
        XCTAssertTrue(view.getSelection()?.contains("connection refused from 10.0.0.1") ?? false)
    }

    /// Keyboard input goes from the view to the pty (TerminalViewDelegate.send → LocalProcess).
    @MainActor func testInputReachesProcess() {
        let view = PtyTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.startProcess(executable: "/bin/cat", args: [], environment: Session(kind: .local).environment,
                          currentDirectory: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        view.send(txt: "marker-42\r")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        view.selectAll()
        let text = view.getSelection() ?? ""
        view.terminate()
        // The tty echoes the line and cat prints it back.
        XCTAssertEqual(text.components(separatedBy: "marker-42").count - 1, 2, "screen: \(text)")
    }

    /// After the process ends, typing does nothing and Enter runs the command again in the same view,
    /// keeping the earlier output (a dropped SSH connection reconnects this way).
    @MainActor func testEnterRestartsEndedProcessInPlace() {
        final class Probe: PtyTerminalViewDelegate {
            var ended = 0, restarts = 0
            func sizeChanged(source: PtyTerminalView, newCols: Int, newRows: Int) {}
            func setTerminalTitle(source: PtyTerminalView, title: String) {}
            func hostCurrentDirectoryUpdate(source: PtyTerminalView, directory: String?) {}
            func processTerminated(source: PtyTerminalView, exitCode: Int32?) { ended += 1; source.offerRestart() }
            func restartRequested(source: PtyTerminalView) { restarts += 1; source.restartProcess() }
        }
        let view = PtyTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let probe = Probe()
        view.processDelegate = probe
        view.startProcess(executable: "/bin/echo", args: ["run-marker"], environment: Session(kind: .local).environment,
                          currentDirectory: nil)
        func screen() -> String { view.selectAll(); return view.getSelection() ?? "" }
        func wait(until ok: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !ok(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        wait { probe.ended == 1 }
        XCTAssertTrue(view.awaitingRestart)
        XCTAssertTrue(screen().contains("Press Enter to reconnect"))

        view.send(txt: "ls")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(probe.restarts, 0, "other keys do not reconnect")

        view.send(txt: "\r")
        wait { probe.ended == 2 }
        XCTAssertEqual(probe.restarts, 1)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(screen().components(separatedBy: "run-marker").count - 1, 2, "output of both runs is kept")
    }
}
