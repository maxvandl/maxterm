import XCTest
import SwiftUI
import SwiftTerm
@testable import MaxTerm

final class SearchTests: MaxTermTestCase {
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
}
