import XCTest

/// Base class for all MaxTerm tests: points MAXTERM_HOME at a temporary folder before anything reads it,
/// so tests never touch the real ~/.maxterm. AppPaths.home is resolved once per process, hence the guard.
class MaxTermTestCase: XCTestCase {
    override class func setUp() {
        super.setUp()
        if ProcessInfo.processInfo.environment["MAXTERM_HOME"] == nil {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent("maxterm-tests-\(UUID().uuidString)")
            setenv("MAXTERM_HOME", home.path, 1)
        }
    }
}
