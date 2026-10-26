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

    // MARK: Host monitor (btop-style tab)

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
