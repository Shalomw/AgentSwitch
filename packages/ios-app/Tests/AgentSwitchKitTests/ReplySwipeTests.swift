import CoreGraphics
import XCTest
@testable import AgentSwitchKit

/// Review #1071: a message pulled to answer — the drag settled at its first move, answered by where it is let go.
final class ReplySwipeTests: XCTestCase {
    private func drag(_ moves: [CGSize]) -> ReplySwipe {
        var s = ReplySwipe()
        for t in moves { s.follow(t) }
        return s
    }

    func testPulledPastTheMarkAnswers() {
        let s = drag([CGSize(width: -14, height: 2), CGSize(width: -40, height: 4), CGSize(width: -90, height: 6)])
        XCTAssertEqual(s.sideways, true)
        XCTAssertEqual(s.offset, -60 - 30 * 0.3, accuracy: 0.001, "past the mark it gives way less")
        XCTAssertTrue(s.answers(at: CGSize(width: -90, height: 6)))
    }

    func testPulledPastAndBackDoesNot() {
        let s = drag([CGSize(width: -14, height: 0), CGSize(width: -80, height: 0), CGSize(width: -30, height: 0)])
        XCTAssertEqual(s.offset, -30)
        XCTAssertFalse(s.answers(at: CGSize(width: -30, height: 0)))
        // Let go further back than its last move: where the finger is then counts.
        XCTAssertFalse(drag([CGSize(width: -14, height: 0), CGSize(width: -80, height: 0)]).answers(at: CGSize(width: -50, height: 0)))
    }

    func testSidewaysThenUpAndDownDoesNot() {
        let s = drag([CGSize(width: -14, height: 1), CGSize(width: -70, height: 10), CGSize(width: -70, height: 160)])
        XCTAssertEqual(s.sideways, true)
        XCTAssertFalse(s.answers(at: CGSize(width: -70, height: 160)))
    }

    func testAScrollIsTheTimelinesAndToTheRightTheSystems() {
        let up = drag([CGSize(width: -6, height: 14), CGSize(width: -90, height: 20)])
        XCTAssertEqual(up.sideways, false)
        XCTAssertEqual(up.offset, 0, "settled at its first move: it does not start following later")
        XCTAssertFalse(up.answers(at: CGSize(width: -90, height: 20)))
        let right = drag([CGSize(width: 14, height: 0), CGSize(width: -90, height: 0)])
        XCTAssertEqual(right.sideways, false)
        XCTAssertFalse(right.answers(at: CGSize(width: -90, height: 0)))
    }

    func testANewDragStartsAfresh() {
        // Cut short (the system took the touch): the view's `@GestureState` goes back to this, nothing kept.
        XCTAssertEqual(ReplySwipe(), drag([]))
        XCTAssertNil(ReplySwipe().sideways)
        XCTAssertFalse(ReplySwipe().answers(at: CGSize(width: -90, height: 0)))
    }
}
