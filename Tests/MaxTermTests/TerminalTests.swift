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


    /// End to end: a real pty process's output reaches the terminal and the highlighter colors it.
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

    /// The one-scan-per-rule tokenizer gives exactly the tokens of searching every rule from every position.
    func testSpansMatchReferenceTokenizer() {
        func reference(_ text: String) -> [String] {
            let rules = OutputLexer.rules, length = (text as NSString).length
            var next = [NSTextCheckingResult?](repeating: nil, count: rules.count)
            var searched = [Int](repeating: -1, count: rules.count)
            var out: [String] = [], pos = 0
            while pos < length {
                var best: Int?
                for (i, rule) in rules.enumerated() {
                    if searched[i] < 0 || (next[i].map { $0.range.location < pos } ?? false) {
                        next[i] = rule.regex.firstMatch(in: text, options: [.withoutAnchoringBounds],
                                                        range: NSRange(location: pos, length: length - pos))
                        searched[i] = pos
                    }
                    guard let m = next[i], m.range.length > 0 else { continue }
                    if best == nil || m.range.location < next[best!]!.range.location { best = i }
                }
                guard let b = best, let m = next[b] else { break }
                out.append("\(b):\(m.range.location):\(m.range.length)")
                pos = NSMaxRange(m.range)
            }
            return out
        }
        func fast(_ text: String) -> [String] {
            // Rebuild match-level tokens from spans: compare the covered ranges instead.
            OutputLexer.spans(in: text).map { "\($0.range.location):\($0.range.length):\($0.scope)" }
        }
        func referenceSpans(_ text: String) -> [String] {
            // Same span expansion as OutputLexer, driven by the reference matches.
            let ns = text as NSString
            return reference(text).flatMap { tok -> [String] in
                let p = tok.split(separator: ":").map { Int($0)! }
                let rule = OutputLexer.rules[p[0]], range = NSRange(location: p[1], length: p[2])
                if rule.perChar {
                    return ns.substring(with: range).enumerated().map { k, ch in
                        "\(range.location + k):1:\(OutputLexer.permissionScope(ch, first: k == 0))"
                    }
                }
                let m = rule.regex.firstMatch(in: text, options: [.withoutAnchoringBounds], range: NSRange(location: range.location, length: ns.length - range.location))!
                var cursor = range.location, r: [String] = []
                let groups = rule.captures.keys.sorted().compactMap { g -> (NSRange, String)? in
                    let gr = m.range(at: g); return gr.location == NSNotFound || gr.length == 0 ? nil : (gr, rule.captures[g]!)
                }.sorted { $0.0.location < $1.0.location }
                for (gr, scope) in groups where gr.location >= cursor {
                    if gr.location > cursor { r.append("\(cursor):\(gr.location - cursor):\(rule.scope)") }
                    r.append("\(gr.location):\(gr.length):\(scope)"); cursor = NSMaxRange(gr)
                }
                if cursor < NSMaxRange(range) { r.append("\(cursor):\(NSMaxRange(range) - cursor):\(rule.scope)") }
                return r
            }
        }
        var samples = [
            "drwxr-xr-x  2 root root 4096 Oct 27 10:39 /var/log --color=auto [-h] (ok) \"quoted 'x'\" 10.0.0.1 fe80::1 aa:bb:cc:dd:ee:ff",
            "2026-10-27T06:39:30 GMT error: cannot connect: connection refused, failed=3 warn 12:30 PM 0x1f 3.14e+10 50%",
            "a=b; c|d && e || f > g < h $HOME *.txt ?? 'unterminated",
            "Не удалось: ошибка 42 — success ✓ 192.168.1.256 1234abcd 20261027T063930Z 27/10/2026",
        ]
        var rng = SystemRandomNumberGenerator()
        let pieces = ["error", " ", "--opt=val", "10.0.0.", "1", "'", "\"", ":", "-", "drwxr-xr-x ", "ab:cd:", "::", "2026-10-", "27", "x", "ok", "not ", "can ", "(", "]", "é", "\r\n", "%", "0x", "ff"]
        for _ in 0..<300 {
            samples.append((0..<Int.random(in: 1...30, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined())
        }
        for s in samples { XCTAssertEqual(fast(s), referenceSpans(s), s) }
    }

    // MARK: Viewport highlighting

    @MainActor private func screenView() -> (NSWindow, PtyTerminalView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let view = PtyTerminalView(frame: window.contentView!.bounds)
        view.highlighter.color = { $0 == "token.error-token" ? .red : $0 == "markup.heading" ? .green : nil }
        window.contentView!.addSubview(view)
        return (window, view)
    }

    /// Foreground of each cell of a visible row, as "." for the default and "c" for any other color.
    @MainActor private func colors(_ view: PtyTerminalView, row: Int, count: Int) -> String {
        guard let t = view.engine else { return "" }
        return t.terminalLock.withLock {
            (0..<count).map { t.getCharData(col: $0, row: row)?.attribute.fg == .defaultColor ? "." : "c" }.joined()
        }
    }

    @MainActor func testViewportHighlighterReachesTerminal() {
        let (_, view) = screenView()
        XCTAssertNotNil(view.engine, "SwiftTerm's TerminalView.terminal moved; update PtyTerminalView.engine")
    }

    /// A background tab's terminal leaves the window with Metal off, so it holds no drawables, and keeps running.
    @MainActor func testBackgroundTerminalLeavesWindowWithoutMetal() {
        let (window, view) = screenView()
        view.removeFromSuperview()
        let container = TerminalContainerView(terminal: view)
        container.frame = window.contentView!.bounds
        window.contentView!.addSubview(container)
        view.startProcess(executable: "/bin/cat", args: [], environment: ["TERM=xterm"], currentDirectory: nil)

        container.setActive(true, metal: true)
        XCTAssertTrue(container.isTerminalAttached)
        XCTAssertNotNil(view.window)
        let hadMetal = view.isUsingMetalRenderer                 // false where Metal is unavailable (CI)

        container.setActive(false, metal: true)
        XCTAssertFalse(container.isTerminalAttached)
        XCTAssertNil(view.window)
        if hadMetal {
            let gone = expectation(description: "metal released")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { gone.fulfill() }
            wait(for: [gone], timeout: 2)
            XCTAssertFalse(view.isUsingMetalRenderer)
        }
        XCTAssertNotNil(view.process, "the process outlives the tab being in the background")

        container.setActive(true, metal: false)
        XCTAssertTrue(container.isTerminalAttached)
        XCTAssertEqual(view.frame.size, container.bounds.size)
        view.terminate()
    }

    @MainActor func testViewportHighlighterColorsOnlyPlainText() {
        let (_, view) = screenView()
        view.feed(text: "an error at 10.0.0.1\r\n\u{1b}[31merror\u{1b}[0m and error\r\n")
        view.highlightNow()
        XCTAssertEqual(colors(view, row: 0, count: 20), "...ccccc....cccccccc")
        // A program's own red stays as it is; plain text on the same row is still highlighted.
        XCTAssertEqual(colors(view, row: 1, count: 15), "ccccc.....ccccc")
        let red = view.engine!.terminalLock.withLock { view.engine!.getCharData(col: 0, row: 1)!.attribute.fg }
        XCTAssertEqual(red, .ansi256(code: 1))
    }

    @MainActor func testViewportHighlighterRestoresEditedRows() {
        let (_, view) = screenView()
        view.feed(text: "error")
        view.highlightNow()
        XCTAssertEqual(colors(view, row: 0, count: 6), "ccccc.")
        view.feed(text: "s\u{8}\u{8}\u{1b}[K")                  // "errors", then erase back to "erro"
        view.highlightNow()
        XCTAssertEqual(colors(view, row: 0, count: 6), "......", "no longer a keyword")
        view.highlighter.enabled = false
        view.feed(text: "\r\nerror")
        view.highlightNow()
        XCTAssertEqual(colors(view, row: 1, count: 5), ".....")
    }

    @MainActor func testViewportHighlighterSkipsAlternateScreen() {
        let (_, view) = screenView()
        view.feed(text: "\u{1b}[?1049herror")
        view.highlightNow()
        XCTAssertEqual(colors(view, row: 0, count: 5), ".....")
        view.feed(text: "\u{1b}[?1049l\r\nerror")
        view.highlightNow()
        XCTAssertEqual(colors(view, row: 1, count: 5), "ccccc")
    }
}
