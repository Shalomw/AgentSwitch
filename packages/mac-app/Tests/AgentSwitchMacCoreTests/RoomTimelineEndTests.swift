import XCTest
@testable import AgentSwitchMacCore

/// A room's timeline at its end or read back (review #1995), whatever is kept clear under its last row.
final class RoomTimelineEndTests: XCTestCase {
    /// A table 1000 high in a view 400 high: the end is where its last row and what is kept under it are in view.
    private func end(under: CGFloat) -> CGFloat { 1000 - 400 + under }

    func testReadBack45PointsIsNotTheEndWithOrWithoutTheLinesRoom() {
        for under: CGFloat in [14, 31] {
            let end = end(under: under)
            XCTAssertTrue(RoomTimelineEnd.reached(offset: end, end: end), "\(under)")
            XCTAssertTrue(RoomTimelineEnd.reached(offset: end - 30, end: end), "\(under)")
            XCTAssertFalse(RoomTimelineEnd.reached(offset: end - 45, end: end), "\(under)")
        }
    }

    func testPastTheEndAndAShortTimelineAreAtTheEnd() {
        XCTAssertTrue(RoomTimelineEnd.reached(offset: 640, end: 631))
        // Shorter than the view: going to the end leaves it at its top.
        XCTAssertTrue(RoomTimelineEnd.reached(offset: -10, end: -10))
    }
}
