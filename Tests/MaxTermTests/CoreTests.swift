import XCTest
import SwiftUI
import Combine
import SwiftTerm
@testable import MaxTerm

final class CoreTests: XCTestCase {
    /// Tests never touch the real ~/.maxterm: everything is written to a temporary MAXTERM_HOME.
    override class func setUp() {
        super.setUp()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("maxterm-tests-\(UUID().uuidString)")
        setenv("MAXTERM_HOME", home.path, 1)
    }

    /// WindTerm's themes ship inside WindTerm.app; point WINDTERM_HOME at its Contents/MacOS to run these locally.
    private func windtermThemes() throws -> [AppTheme] {
        let themes = ThemeLoader.loadAll()
        guard themes.contains(where: { $0.name == "dige-black" }) else {
            throw XCTSkip("WindTerm.app not found (set WINDTERM_HOME=/path/WindTerm.app/Contents/MacOS)")
        }
        return themes
    }

    func testConfigLivesInMaxtermHome() {
        XCTAssertEqual(AppPaths.home.path, ProcessInfo.processInfo.environment["MAXTERM_HOME"])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let a = Settings(file: file)
        a.set(.theme, "dige-white"); a.set(.fontSize, 14.0); a.set(.recentAddresses, ["a@b", "c"])
        let b = Settings(file: file)
        XCTAssertEqual(b.string(.theme), "dige-white")
        XCTAssertEqual(b.double(.fontSize), 14)
        XCTAssertEqual(b.strings(.recentAddresses), ["a@b", "c"])
        XCTAssertNil(b.bool(.windtermImported))
    }

    func testLoadsWindTermThemes() throws {
        let themes = try windtermThemes()
        let names = themes.map(\.name)
        XCTAssertTrue(names.contains("dige-black"), "found: \(names)")
        XCTAssertTrue(names.contains("dige-white"))
        let black = themes.first { $0.name == "dige-black" }!
        XCTAssertEqual(black.ansi.count, 16)
        XCTAssertEqual(black.background.usingColorSpace(.sRGB)!.redComponent, 0x1c / 255, accuracy: 0.01)
        XCTAssertEqual(black.ansi[1].usingColorSpace(.sRGB)!.redComponent, 0xC4 / 255, accuracy: 0.01) // ansiRed #C4265E
    }

    func testParseAddress() {
        let t = SSHTarget.parse("root@10.0.0.1:2222", aliases: [])
        XCTAssertEqual(t?.user, "root"); XCTAssertEqual(t?.host, "10.0.0.1"); XCTAssertEqual(t?.port, 2222)
        XCTAssertEqual(t?.sshArgs, ["-p", "2222", "--", "root@10.0.0.1"])
        XCTAssertEqual(SSHTarget.parse("gh", aliases: ["gh"])?.sshArgs, ["--", "gh"])
        XCTAssertNil(SSHTarget.parse("  ", aliases: []))
    }

    func testColorParse() {
        XCTAssertEqual(ColorParse.parse("#805050FF")!.usingColorSpace(.sRGB)!.alphaComponent, 0x80 / 255, accuracy: 0.01)
        XCTAssertNotNil(ColorParse.parse("white, #f0f0f8ff"))
        XCTAssertNil(ColorParse.parse("nonsense"))
    }

    func testSearchMatcherOptions() {
        let lines = ["foo Foo food", "error: x", "a.b axb"]
        XCTAssertEqual(SearchMatcher.count("foo", SearchOptions(), in: lines), 3)
        XCTAssertEqual(SearchMatcher.count("foo", SearchOptions(caseSensitive: true), in: lines), 2)
        XCTAssertEqual(SearchMatcher.count("foo", SearchOptions(wholeWord: true), in: lines), 2)
        XCTAssertEqual(SearchMatcher.count("a.b", SearchOptions(), in: lines), 1)          // literal dot
        XCTAssertEqual(SearchMatcher.count("a.b", SearchOptions(regex: true), in: lines), 2)
        XCTAssertEqual(SearchMatcher.count("err(or", SearchOptions(), in: lines), 0)       // literal, no crash
        XCTAssertNil(SearchMatcher.regex("err(or", SearchOptions(regex: true)))            // invalid regex
        XCTAssertEqual(SearchMatcher.count("", SearchOptions(), in: lines), 0)
    }

    func testWindTermImportParse() {
        let json = """
        [{"session.group":"corp>misc","session.label":"web1","session.port":22,"session.protocol":"SSH",
          "session.target":"10.0.0.5","session.user":"root","session.uuid":"2C1D7A55-9E0B-4F7E-8B61-3A2F0C4D5E6F",
          "ssh.identityFilePath":"Users/me/.ssh/k","session.autoLogin":"SECRET"},
         {"session.group":"x","session.label":"db","session.port":2222,"session.protocol":"SSH","session.target":"db.local",
          "ssh.identityFilePath.macos":"~/.ssh/a","ssh.identityFilePath":"/other"},
         {"session.group":"Shell sessions","session.label":"bash","session.protocol":"Shell","session.target":"/bin/bash"}]
        """
        let s = WindTermImport.parse(Data(json.utf8))
        XCTAssertEqual(s.count, 2)                                              // Shell entry skipped
        XCTAssertEqual(s[0].id.uuidString, "2C1D7A55-9E0B-4F7E-8B61-3A2F0C4D5E6F")
        XCTAssertEqual(s[0].group, "corp>misc")
        XCTAssertNil(s[0].target.port)                                          // 22 is ssh's default
        XCTAssertEqual(s[0].target.identityFile, "/Users/me/.ssh/k")           // leading slash restored
        XCTAssertEqual(s[0].target.sshArgs, ["-i", "/Users/me/.ssh/k", "--", "root@10.0.0.5"])
        XCTAssertEqual(s[1].target.port, 2222)
        XCTAssertEqual(s[1].target.identityFile, "~/.ssh/a")                    // macOS path wins
    }

    func testSessionTreeNesting() {
        let mk = { (g: String, n: String) in SavedSession(name: n, group: g, target: SSHTarget(host: n)) }
        let items = [mk("corp>misc", "b"), mk("corp>misc", "a"), mk("acme", "c")]
        let closed = SessionTree.rows(items) { _ in false }
        XCTAssertEqual(closed.map(\.id), ["g:acme", "g:corp"])
        let open = SessionTree.rows(items) { _ in true }
        let names: [String] = open.map {
            switch $0.kind { case .folder(_, let n, _): return "\($0.depth)/" + n; case .session(let s): return "\($0.depth)-" + s.name }
        }
        XCTAssertEqual(names, ["0/acme", "1-c", "0/corp", "1/misc", "2-a", "2-b"])
    }

    @MainActor func testScpLocalCopyAndMkdir() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        try fm.createDirectory(at: a, withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try "hi".write(to: a.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)

        let left = FilerModel(), right = FilerModel()
        left.configure(target: nil, path: a.path)
        right.configure(target: nil, path: b.path)
        await left.copy(["f.txt"], to: right)
        XCTAssertEqual(try String(contentsOf: b.appendingPathComponent("f.txt"), encoding: .utf8), "hi")
        await right.makeDirectory("new dir")
        var isDir: ObjCBool = false
        XCTAssertTrue(fm.fileExists(atPath: b.appendingPathComponent("new dir").path, isDirectory: &isDir) && isDir.boolValue)
        XCTAssertEqual(left.fullPath("x"), a.appendingPathComponent("x").path)
    }

    private func tagged(_ s: String) -> String {
        WindLexer.colorize(s) { scope in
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

    func testThemeScopesAndBundledFonts() throws {
        let black = try windtermThemes().first { $0.name == "dige-black" }!
        _ = ThemeManager.shared                                              // registers the bundled fonts
        XCTAssertNotNil(black.color(forScope: "token.error-token.macos"))
        XCTAssertEqual(black.color(forScope: "string.quoted.double.macos")!.usingColorSpace(.sRGB)!.blueComponent,
                       0x74 / 255, accuracy: 0.01)                          // "string": #E6DB74
        XCTAssertEqual(black.fontFamilies.first, "RobotoMono Nerd Font")
        XCTAssertEqual(black.fontSize, 13)
        let families = NSFontManager.shared.availableFontFamilies
        XCTAssertTrue(families.contains("RobotoMono Nerd Font"), "registered from WindTerm.app")
        XCTAssertTrue(families.contains("Roboto Mono"))
    }

    func testLocalSessionUsesZshWithFullEnvironment() {
        let s = Session(kind: .local)
        XCTAssertEqual(s.command.path, "/bin/zsh")
        XCTAssertEqual(s.command.args, ["-l"])
        let env = Set(s.environment)
        XCTAssertTrue(env.contains("SHELL=/bin/zsh"))
        XCTAssertTrue(env.contains("TERM=xterm-256color"))
        if let sock = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] {
            XCTAssertTrue(env.contains("SSH_AUTH_SOCK=" + sock))             // ssh-agent stays reachable
        }
        XCTAssertFalse(Session(kind: .scp(SSHTarget(host: "h"))).isLocal)
    }

    /// End to end: a real pty process's output reaches the terminal through the highlighter.
    @MainActor func testProcessOutputPassesThroughHighlighter() {
        final class Probe: WindTerminalViewDelegate {
            let done: XCTestExpectation
            init(_ done: XCTestExpectation) { self.done = done }
            func sizeChanged(source: WindTerminalView, newCols: Int, newRows: Int) {}
            func setTerminalTitle(source: WindTerminalView, title: String) {}
            func hostCurrentDirectoryUpdate(source: WindTerminalView, directory: String?) {}
            func processTerminated(source: WindTerminalView, exitCode: Int32?) { done.fulfill() }
        }
        let view = WindTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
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
        let view = WindTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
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

    @MainActor func testConnectionStatusForBookmarks() {
        let store = SessionStore()
        let t = SSHTarget(host: "10.9.9.9", user: "root")
        XCTAssertNil(store.connectionStatus(for: t))                           // no tab: no dot
        store.open(.ssh(t), name: "x")
        XCTAssertEqual(store.connectionStatus(for: t), true)                   // green
        var changed = false
        let watch = store.objectWillChange.sink { changed = true }
        store.current!.connected = false
        XCTAssertTrue(changed, "store republishes connection changes")
        XCTAssertEqual(store.connectionStatus(for: t), false)                  // red
        XCTAssertNil(store.connectionStatus(for: SSHTarget(host: "10.9.9.9")))  // different user
        store.close(store.current!)
        XCTAssertNil(store.connectionStatus(for: t))
        watch.cancel()
    }

    func testScpProgressLineParse() {
        let a = ScpProgressLine.parse("big.bin                                        45%   12MB   3.2MB/s   00:05 ETA")
        XCTAssertEqual(a, ScpProgressLine(file: "big.bin", percent: 45, transferred: 12 * 1024 * 1024, rate: "3.2MB/s", eta: "00:05"))
        let b = ScpProgressLine.parse("my file.txt                                   100%  345     12.3KB/s   00:00    ")
        XCTAssertEqual(b?.file, "my file.txt"); XCTAssertEqual(b?.percent, 100); XCTAssertEqual(b?.transferred, 345)
        let c = ScpProgressLine.parse("x.iso                                           3%   31MB - stalled -")
        XCTAssertEqual(c?.rate, "- stalled -"); XCTAssertEqual(c?.eta, "")
        XCTAssertNil(ScpProgressLine.parse("scp: /root/nope: No such file or directory"))
    }

    /// The pty pipeline end to end, with a stand-in for scp that prints progress like OpenSSH does.
    @MainActor func testScpTransferProgressPipeline() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("fake-scp-\(UUID().uuidString).sh")
        try """
        #!/bin/sh
        printf 'a.bin   10%%  100KB  1.0MB/s   00:09 ETA\\r'
        printf 'a.bin  100%% 1000KB  1.0MB/s   00:01    \\r\\n'
        printf 'b.bin   50%%  512KB  2.0MB/s   00:01 ETA\\r'
        printf 'b.bin  100%% 1024KB  2.0MB/s   00:01    \\r\\n'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }

        let t = ScpTransfer()
        let r = await t.run([], title: "Uploading", totalBytes: 2024 * 1024, executable: script.path)
        XCTAssertEqual(r.code, 0)
        XCTAssertEqual(t.filesDone, 2)
        XCTAssertEqual(t.doneBytes, 2024 * 1024)
        XCTAssertEqual(t.overall, 1)
        XCTAssertFalse(t.running)

        let fail = FileManager.default.temporaryDirectory.appendingPathComponent("fail-scp-\(UUID().uuidString).sh")
        try "#!/bin/sh\necho 'scp: /root/x: No such file or directory' >&2\nexit 1\n".write(to: fail, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fail.path)
        defer { try? FileManager.default.removeItem(at: fail) }
        let e = await t.run([], title: "x", totalBytes: nil, executable: fail.path)
        XCTAssertEqual(e.code, 1)
        XCTAssertEqual(e.output, "scp: /root/x: No such file or directory")
    }

    func testControlFMatchesOnlyControlF() {
        func key(_ chars: String, _ mods: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                             context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: 3)!
        }
        XCTAssertTrue(FindKeyMonitor.isControlF(key("f", .control)))
        XCTAssertTrue(FindKeyMonitor.isControlF(key("f", [.control, .capsLock])))
        XCTAssertFalse(FindKeyMonitor.isControlF(key("f", .command)))
        XCTAssertFalse(FindKeyMonitor.isControlF(key("F", [.control, .shift])))
        XCTAssertFalse(FindKeyMonitor.isControlF(key("f", [])))
        XCTAssertFalse(FindKeyMonitor.isControlF(key("g", .control)))
    }

    /// The close button (SearchModel.hide) must actually remove the bar from the screen.
    @MainActor func testFindBarDisappearsOnHide() {
        let model = SearchModel()
        let host = NSHostingView(rootView: SearchBarHost(model: model).frame(width: 600))
        func height() -> CGFloat {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        XCTAssertEqual(height(), 0)
        model.visible = true
        XCTAssertGreaterThan(height(), 20)
        model.hide()                                   // what the ✕ button calls
        XCTAssertFalse(model.visible)
        XCTAssertEqual(height(), 0)
    }

    func testEmptyGroupsCreateNestAndDelete() {
        let lib = SessionLibrary()
        lib.addGroup(" staging > db ")                                   // trimmed, nested
        lib.addGroup("staging>db")                                        // duplicate ignored
        XCTAssertEqual(lib.emptyGroups, ["staging>db"])
        XCTAssertEqual(SessionLibrary().emptyGroups, ["staging>db"], "persisted in groups.json")

        let rows = SessionTree.rows([], groups: lib.emptyGroups) { _ in true }
        XCTAssertEqual(rows.map(\.id), ["g:staging", "g:staging>db"])

        lib.upsert(SavedSession(name: "pg", group: "staging>db", target: SSHTarget(host: "h")))
        XCTAssertTrue(lib.hasSessions(in: "staging"))
        lib.removeGroup("staging")                                        // refused: has sessions
        XCTAssertEqual(lib.emptyGroups, ["staging>db"])
        lib.remove(lib.items.first { $0.name == "pg" }!)
        lib.removeGroup("staging")                                        // removes subgroups too
        XCTAssertEqual(lib.emptyGroups, [])
    }

    // MARK: Security regressions

    /// OSC 52 queries must not leak the clipboard; writes are capped.
    @MainActor func testClipboardCannotBeReadByTerminalOutput() {
        let view = WindTerminalView(frame: .zero)
        XCTAssertNil(view.clipboardRead(source: view))
    }

    func testOutputLinksLimitedToWebAndMail() {
        XCTAssertNotNil(WindTerminalView.safeLinkURL("https://example.com/a"))
        XCTAssertNotNil(WindTerminalView.safeLinkURL("mailto:a@b.c"))
        XCTAssertNil(WindTerminalView.safeLinkURL("file:///Applications/Calculator.app"))
        XCTAssertNil(WindTerminalView.safeLinkURL("x-apple.systempreferences:com.apple.preference.security"))
        XCTAssertNil(WindTerminalView.safeLinkURL("smb://evil/share"))
        XCTAssertNil(WindTerminalView.safeLinkURL("/etc/passwd"))
    }

    func testUnterminatedEscapeDoesNotSwallowOutput() {
        let h = OutputHighlighter()
        var input = Array("\u{1b}]0;".utf8)
        input += [UInt8](repeating: UInt8(ascii: "a"), count: OutputHighlighter.maxPending + 10)
        XCTAssertEqual(h.process(input[...]).count, input.count, "passed through instead of buffered forever")
        XCTAssertEqual(String(decoding: h.process(Array("next".utf8)[...]), as: UTF8.self), "next")
    }

    func testHostsCannotInjectSshOptions() {
        XCTAssertNil(SSHTarget.parse("-oProxyCommand=touch /tmp/pwned", aliases: []))
        XCTAssertNil(SSHTarget.parse("-oProxyCommand=x@host", aliases: []))
        XCTAssertNil(SSHTarget.parse("root@-oProxyCommand=x", aliases: []))
        XCTAssertNil(SSHTarget.parse("-x", aliases: ["-x"]))
        XCTAssertNil(SSHTarget.parse("host:0", aliases: []))
        XCTAssertNil(SSHTarget.parse("host:70000", aliases: []))
        // Saved/imported targets that slip through are still operands, never options.
        let evil = SSHTarget(host: "-oProxyCommand=touch /tmp/pwned")
        XCTAssertEqual(evil.sshArgs, ["--", "-oProxyCommand=touch /tmp/pwned"])
        XCTAssertEqual(evil.scpOptions.last, "--")
        XCTAssertEqual(SSHTarget(host: "a", viaAlias: true).scpOptions, ["--"])
    }

    func testConfigFilesArePrivate() throws {
        let fm = FileManager.default
        let dirMode = try fm.attributesOfItem(atPath: AppPaths.home.path)[.posixPermissions] as? Int
        XCTAssertEqual(dirMode, 0o700)
        let lib = SessionLibrary()
        lib.upsert(SavedSession(name: "x", group: "g", target: SSHTarget(host: "h")))
        XCTAssertEqual(try fm.attributesOfItem(atPath: AppPaths.sessions.path)[.posixPermissions] as? Int, 0o600)
        lib.remove(lib.items.first { $0.name == "x" }!)
    }

    @MainActor func testLockBlocksInputAndSessionActions() {
        func key(_ chars: String, _ mods: NSEvent.ModifierFlags, _ code: UInt16) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                             context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        }
        XCTAssertFalse(LockKeyMonitor.allowedWhileLocked(key("l", [], 37)))        // typing into the shell
        XCTAssertFalse(LockKeyMonitor.allowedWhileLocked(key("t", .command, 17)))  // menu shortcuts
        XCTAssertFalse(LockKeyMonitor.allowedWhileLocked(key("c", .control, 8)))
        XCTAssertTrue(LockKeyMonitor.allowedWhileLocked(key("\r", [], 36)))        // Unlock button
        XCTAssertTrue(LockKeyMonitor.allowedWhileLocked(key("q", .command, 12)))

        let store = SessionStore()
        store.locked = true
        store.open(.ssh(SSHTarget(host: "h")))
        XCTAssertTrue(store.sessions.isEmpty, "no new sessions under the lock")
        store.locked = false
        store.open(.ssh(SSHTarget(host: "h")))
        store.locked = true
        store.close(store.current!)
        XCTAssertEqual(store.sessions.count, 1, "no closing tabs under the lock")
        store.close(store.current!, force: true)                                   // the shell exited by itself
        XCTAssertTrue(store.sessions.isEmpty)
    }

    // MARK: CPU / memory monitor

    private static let procBlock = """
    cpu  4705 356 584 3699 23 0 23 0 0 0
    MemTotal:        8000000 kB
    MemAvailable:    2000000 kB
    SwapTotal:       1048576 kB
    SwapFree:         524288 kB
    0.52 0.58 0.59 1/389 12345
    """

    func testProcSnapshotParseAndCpuDelta() {
        let a = ProcSnapshot.parse(Self.procBlock)
        XCTAssertEqual(a.cpuTotal, 4705 + 356 + 584 + 3699 + 23 + 0 + 23 + 0)
        XCTAssertEqual(a.cpuIdle, 3699 + 23)
        XCTAssertEqual(a.memTotalKB, 8_000_000); XCTAssertEqual(a.memAvailableKB, 2_000_000)
        XCTAssertEqual(a.swapFreeKB, 524_288)
        XCTAssertEqual(a.load, [0.52, 0.58, 0.59])
        var b = a; b.cpuTotal += 200; b.cpuIdle += 50                    // 150 of 200 ticks busy
        XCTAssertEqual(ProcSnapshot.cpuPercent(from: a, to: b), 75)
        XCTAssertNil(ProcSnapshot.cpuPercent(from: b, to: a))             // counters went backwards (reboot)
    }

    @MainActor func testMonitorIngestBuildsSamples() {
        let m = MonitorModel(target: SSHTarget(host: "h"))
        var snap = ProcSnapshot.parse(Self.procBlock)
        m.ingest(snap)
        XCTAssertTrue(m.samples.isEmpty, "the first snapshot only sets the baseline")
        for i in 1...(MonitorModel.window + 5) {
            snap.cpuTotal += 100; snap.cpuIdle += 75
            m.ingest(snap, at: Date(timeIntervalSince1970: Double(i)))
        }
        XCTAssertEqual(m.samples.count, MonitorModel.window)
        XCTAssertEqual(m.samples.last?.cpu, 25)
        XCTAssertEqual(m.samples.last?.memory, 75)                          // 6 of 8 GB used
        XCTAssertEqual(m.state, .live)
    }

    /// The remote loop, run locally against fake /proc files for two rounds, parses into valid snapshots.
    func testMonitorRemoteScriptOutput() throws {
        let fm = FileManager.default
        let proc = fm.temporaryDirectory.appendingPathComponent("fakeproc-\(UUID().uuidString)")
        try fm.createDirectory(at: proc, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: proc) }
        let lines = Self.procBlock.split(separator: "\n").map(String.init)
        try (lines[0] + "\ncpu0 1 2 3 4\n").write(to: proc.appendingPathComponent("stat"), atomically: true, encoding: .utf8)
        try (lines[1...4].joined(separator: "\n") + "\nBuffers: 1 kB\n").write(to: proc.appendingPathComponent("meminfo"), atomically: true, encoding: .utf8)
        try (lines[5] + "\n").write(to: proc.appendingPathComponent("loadavg"), atomically: true, encoding: .utf8)

        let script = MonitorModel.remoteScript
            .replacingOccurrences(of: "/proc/", with: proc.path + "/")
            .replacingOccurrences(of: "while :; do", with: "for i in 1 2; do")
            .replacingOccurrences(of: "sleep \(MonitorModel.interval)", with: "true")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        let out = Pipe(); p.standardOutput = out
        try p.run(); p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let blocks = text.components(separatedBy: "---\n").filter { !$0.isEmpty }
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks.map { ProcSnapshot.parse($0) }, [ProcSnapshot.parse(Self.procBlock), ProcSnapshot.parse(Self.procBlock)])
    }
}
