import XCTest
@testable import AgentSwitchMacCore

/// Only full screen asks the system to hide the menu bar while AgentSwitch is in front (AppKit does it for a window
/// that is full screen). A request that still stands when no window is full screen is left over and is taken back
/// (2026-10-05: the menu bar hid whenever the app came to the front, in an ordinary window, until the app was restarted).
final class StalePresentationTests: XCTestCase {
    func testARequestWithoutAFullScreenWindowIsLeftOver() {
        XCTAssertFalse(StalePresentation.isStale(options: 0, anyWindowFullScreen: false))
        XCTAssertFalse(StalePresentation.isStale(options: 0, anyWindowFullScreen: true))
        // Full screen's own: full screen, the menu bar and the Dock hiding themselves.
        XCTAssertFalse(StalePresentation.isStale(options: 1029, anyWindowFullScreen: true))
        XCTAssertTrue(StalePresentation.isStale(options: 1029, anyWindowFullScreen: false))
        // Without the full-screen flag (the Dock and the menu bar hiding themselves): not surely full screen's.
        XCTAssertFalse(StalePresentation.isStale(options: 5, anyWindowFullScreen: false))
        XCTAssertFalse(StalePresentation.isStale(options: 1, anyWindowFullScreen: false))
    }

    func testItIsTakenBackOnlyWhenSeenTwiceRunning() {
        // Entering and leaving full screen pass through such a moment: once is not enough.
        var watch = StalePresentation.Watch()
        XCTAssertFalse(watch.shouldReset(options: 1029, anyWindowFullScreen: false))
        XCTAssertTrue(watch.shouldReset(options: 1029, anyWindowFullScreen: false))
        // Taken back: the count starts again.
        XCTAssertFalse(watch.shouldReset(options: 1029, anyWindowFullScreen: false))
        XCTAssertFalse(watch.shouldReset(options: 1029, anyWindowFullScreen: true))
        XCTAssertFalse(watch.shouldReset(options: 1029, anyWindowFullScreen: false))
        XCTAssertFalse(watch.shouldReset(options: 0, anyWindowFullScreen: false))
        XCTAssertFalse(watch.shouldReset(options: 1024 | 2048 | 1029, anyWindowFullScreen: false))
        XCTAssertTrue(watch.shouldReset(options: 1024 | 2048 | 1029, anyWindowFullScreen: false))
    }

    /// Audit #1069, review #1268: the same request twice running, only one surely full screen's, and what is set
    /// instead always allowed (AppKit stops the app at a combination it does not allow).
    func testOnlyTheSameSurelyFullScreenRequestTwiceIsTakenBackToTheDefault() {
        var watch = StalePresentation.Watch()
        XCTAssertNil(watch.reset(options: 1029, anyWindowFullScreen: false))
        XCTAssertNil(watch.reset(options: 1024 | 1, anyWindowFullScreen: false), "another request the second time: not the same left over")
        XCTAssertEqual(watch.reset(options: 1024 | 1, anyWindowFullScreen: false), 0)
        // Someone's own flag beside it (switching processes disabled, 1 << 5, which AppKit ties to the Dock's hiding):
        // left alone — 1061 and 37 stand as they are.
        XCTAssertNil(watch.reset(options: 1029 | 32, anyWindowFullScreen: false))
        XCTAssertNil(watch.reset(options: 1029 | 32, anyWindowFullScreen: false))
        XCTAssertNil(watch.reset(options: 37, anyWindowFullScreen: false))
        XCTAssertNil(watch.reset(options: 37, anyWindowFullScreen: false))
        // The Dock and the menu bar hidden outright, or only the Dock hiding itself: not full screen's.
        XCTAssertNil(watch.reset(options: 2 | 8, anyWindowFullScreen: false))
        XCTAssertNil(watch.reset(options: 2 | 8, anyWindowFullScreen: false))
        XCTAssertNil(watch.reset(options: 1, anyWindowFullScreen: false))
        XCTAssertNil(watch.reset(options: 1, anyWindowFullScreen: false))
    }
}
