import AgentSwitchLive
import XCTest
@testable import AgentSwitchKit

/// A turn's end told as a notification or not (lead #2052, #2066, #2069, review #2064). Made-up terminals only.
final class LiveEndNoticeTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_765_400_000.25)
    private var end: LiveFeed.End { LiveFeed.End(id: "t1", title: "api", line: "ok", ok: true, at: at) }
    private func carded(_ id: String = "t1", at: Date? = nil) -> LiveState.End {
        LiveState.End(id: id, title: "api", line: "ok", ok: true, at: at ?? self.at)
    }

    func testNotInFront() {
        XCTAssertFalse(LiveEndNotice.tells(end, inFront: true, cards: []), "in front the app shows it (user #2065)")
    }

    func testBehindWithNoCardItIsTold() {
        XCTAssertTrue(LiveEndNotice.tells(end, inFront: false, cards: []))
    }

    /// Review #2064: the Mac pushed a start as work began, the phone never told it of that card, the turn ended — the
    /// Mac pushes no result to it, the card still says what was at work: told all the same.
    func testACardThatDoesNotCarryItDoesNotStopIt() {
        let atWork = LiveState(rows: [], running: 1, waiting: 0)
        XCTAssertTrue(LiveEndNotice.tells(end, inFront: false, cards: [atWork]))
        let another = LiveState(rows: [], running: 0, waiting: 0, ended: [carded("t2")], result: carded("t2"))
        XCTAssertTrue(LiveEndNotice.tells(end, inFront: false, cards: [another]), "another terminal's end")
        let earlier = LiveState(rows: [], running: 0, waiting: 0, ended: [carded(at: at.addingTimeInterval(-30))])
        XCTAssertTrue(LiveEndNotice.tells(end, inFront: false, cards: [earlier]), "the same terminal's turn before")
    }

    func testACardTheMacPushedWithItStopsIt() {
        let popped = LiveState(rows: [], running: 0, waiting: 0, result: carded(at: at.addingTimeInterval(0.0004)))
        XCTAssertFalse(LiveEndNotice.tells(end, inFront: false, cards: [popped]), "on show by itself (a double's rounding apart)")
        let listed = LiveState(rows: [], running: 0, waiting: 0, ended: [carded("t2"), carded()])
        XCTAssertFalse(LiveEndNotice.tells(end, inFront: false, cards: [LiveState(rows: [], running: 1, waiting: 0), listed]), "listed")
    }
}
