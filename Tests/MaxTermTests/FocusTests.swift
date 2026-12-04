import XCTest
import SwiftUI
@testable import MaxTerm

final class FocusTests: MaxTermTestCase {
    /// With Metal on, a click lands on SwiftTerm's Metal layer view, which does not accept the keyboard, so AppKit
    /// leaves it where it was: after typing in the sidebar filter the terminal looked frozen.
    @MainActor func testClickOnTerminalTakesKeyboardFromFilter() throws {
        let store = SessionStore()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: ContentView().environmentObject(store))
        func spin(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        store.open(.shell("/bin/cat")); spin(1.5)
        let terminal = try XCTUnwrap(store.sessions.first?.terminalView)
        defer { terminal.terminate() }
        XCTAssertTrue(window.firstResponder === terminal)
        store.gotoSession(); spin(0.5)
        XCTAssertTrue(window.firstResponder is NSTextView, "the filter field should have the keyboard")

        let point = terminal.convert(NSPoint(x: terminal.bounds.midX, y: terminal.bounds.midY), to: nil)
        let content = try XCTUnwrap(window.contentView)
        let hit = try XCTUnwrap(content.hitTest(content.convert(point, from: nil)))
        let down = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        hit.mouseDown(with: down)
        XCTAssertTrue(window.firstResponder === terminal)
    }
}
