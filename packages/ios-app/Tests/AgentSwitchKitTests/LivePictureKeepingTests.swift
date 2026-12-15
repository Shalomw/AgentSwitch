import XCTest
@testable import AgentSwitchKit

/// The card's pictures kept past the feed that wanted them, so the list the Macs are told stays put (lead #2224).
/// Made-up names.
final class LivePictureKeepingTests: XCTestCase {
    func testAnotherSpeakerAddsButTakesNothingAway() {
        var keeping = LivePictureKeeping()
        XCTAssertEqual(keeping.keep(["a", "b"], classic: true), ["a", "b"])
        // b spoke before, c now: b stays.
        XCTAssertEqual(keeping.keep(["a", "c"], classic: true), ["a", "b", "c"])
        // Back to a and b: nothing new, the list as it was.
        XCTAssertEqual(keeping.keep(["a", "b"], classic: true), ["a", "b", "c"])
    }

    func testTheFeedAwayForAMomentKeepsAll() {
        var keeping = LivePictureKeeping()
        _ = keeping.keep(["a", "b"], classic: false)
        XCTAssertEqual(keeping.keep([], classic: false), ["a", "b"])
    }

    func testAnotherLookBeginsAgain() {
        var keeping = LivePictureKeeping()
        _ = keeping.keep(["a", "b"], classic: true)
        XCTAssertEqual(keeping.keep(["x"], classic: false), ["x"])
        XCTAssertEqual(keeping.keep(["a"], classic: true), ["a"], "nor what it kept in that look before")
    }

    func testPastTheMostTheLeastLatelyWantedGo() {
        var keeping = LivePictureKeeping()
        let most = LivePictureKeeping.most
        _ = keeping.keep(Set((0 ..< most).map { "old\($0)" }), classic: true)
        _ = keeping.keep(["old0"], classic: true)
        let kept = keeping.keep(["new"], classic: true)
        XCTAssertEqual(kept.count, most)
        XCTAssertTrue(kept.contains("new"))
        XCTAssertTrue(kept.contains("old0"), "wanted since")
        // One of the others made room: which, by name, among those wanted as long ago.
        XCTAssertEqual(Set((0 ..< most).map { "old\($0)" }).subtracting(kept).count, 1)
    }

    func testAllWantedNowStayEvenAtTheMost() {
        var keeping = LivePictureKeeping()
        let most = LivePictureKeeping.most
        _ = keeping.keep(Set((0 ..< most).map { "old\($0)" }), classic: true)
        let now = Set((0 ..< 10).map { "new\($0)" })
        let kept = keeping.keep(now, classic: true)
        XCTAssertEqual(kept.count, most)
        XCTAssertTrue(now.isSubset(of: kept))
    }
}
