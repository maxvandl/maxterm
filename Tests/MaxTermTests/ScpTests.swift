import XCTest
import AppKit
@testable import MaxTerm

final class ScpTests: MaxTermTestCase {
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
    func testSshMultiplexOptionsFitTheSocketPathLimit() {
        XCTAssertEqual(FilerModel.multiplexOptions(socketDir: URL(fileURLWithPath: "/tmp/mt")),
                       ["-o", "ControlMaster=auto", "-o", "ControlPath=/tmp/mt/%C", "-o", "ControlPersist=60"])
        let deep = URL(fileURLWithPath: "/" + String(repeating: "x", count: 64))
        XCTAssertEqual(FilerModel.multiplexOptions(socketDir: deep), [], "ssh would fail with ControlPath too long")
    }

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
}

final class ScpKeyTests: MaxTermTestCase {
    func testCursorMovesAndClamps() {
        let names = ["..", "a", "b", "c"]
        XCTAssertEqual(ScpKey.target(in: names, from: nil, step: 1), "..")
        XCTAssertEqual(ScpKey.target(in: names, from: nil, step: -1), "c")
        XCTAssertEqual(ScpKey.target(in: names, from: "a", step: 1), "b")
        XCTAssertEqual(ScpKey.target(in: names, from: "a", step: -1), "..")
        XCTAssertEqual(ScpKey.target(in: names, from: "..", step: -1), "..")
        XCTAssertEqual(ScpKey.target(in: names, from: "c", step: 1), "c")
        XCTAssertEqual(ScpKey.target(in: names, from: "a", step: ScpKey.page), "c")
        XCTAssertEqual(ScpKey.target(in: names, from: "a", step: .max), "c")
        XCTAssertEqual(ScpKey.target(in: names, from: "c", step: .min), "..")
        XCTAssertEqual(ScpKey.target(in: names, from: "gone", step: 1), "..")
        XCTAssertNil(ScpKey.target(in: [], from: nil, step: 1))
    }

    func testKeysDecode() {
        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = []) -> ScpKey? {
            ScpKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                    keyCode: code)!)
        }
        XCTAssertEqual(key(125), .move(step: 1, extend: false))
        XCTAssertEqual(key(126, .shift), .move(step: -1, extend: true))
        XCTAssertEqual(key(125, .command), .move(step: .max, extend: false))
        XCTAssertEqual(key(36), .open)
        XCTAssertEqual(key(51), .up)
        XCTAssertEqual(key(49), .toggle)
        XCTAssertEqual(key(48), .switchPanel)
        XCTAssertNil(key(51, .command))   // ⌘⌫ is not ours
        XCTAssertNil(key(0))              // "a"
    }
}

final class ClickGestureTests: MaxTermTestCase {
    func testSmallMovementStillCounts() {
        XCTAssertTrue(ClickGesture.isClick(.zero))
        XCTAssertTrue(ClickGesture.isClick(CGSize(width: 3, height: -4)))
        XCTAssertFalse(ClickGesture.isClick(CGSize(width: 0, height: 30)))
    }
}
