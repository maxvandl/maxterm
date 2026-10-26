import XCTest
@testable import MaxTerm

final class SecurityTests: MaxTermTestCase {
    /// OSC 52 queries must not leak the clipboard; writes are capped.
    @MainActor func testClipboardCannotBeReadByTerminalOutput() {
        let view = PtyTerminalView(frame: .zero)
        XCTAssertNil(view.clipboardRead(source: view))
    }

    func testOutputLinksLimitedToWebAndMail() {
        XCTAssertNotNil(PtyTerminalView.safeLinkURL("https://example.com/a"))
        XCTAssertNotNil(PtyTerminalView.safeLinkURL("mailto:a@b.c"))
        XCTAssertNil(PtyTerminalView.safeLinkURL("file:///Applications/Calculator.app"))
        XCTAssertNil(PtyTerminalView.safeLinkURL("x-apple.systempreferences:com.apple.preference.security"))
        XCTAssertNil(PtyTerminalView.safeLinkURL("smb://evil/share"))
        XCTAssertNil(PtyTerminalView.safeLinkURL("/etc/passwd"))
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
}
