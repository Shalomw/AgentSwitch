import XCTest
@testable import AgentSwitchKit

/// Which card the app keeps and when it ends it with nothing to show (lead #2017, review #2036, #2060). Made-up ids.
final class LiveCardKeepingTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_765_400_000)

    func testTheMacsCardIsTheOneKept() {
        XCTAssertEqual(LiveCardKeeping.pick(["A", "B"], keptByMac: "B"), "B", "the Mac's, though not first")
        XCTAssertEqual(LiveCardKeeping.pick(["A", "B"], keptByMac: nil), "A")
        XCTAssertEqual(LiveCardKeeping.pick(["A", "B"], keptByMac: "C"), "A", "the Mac's not on show: the first")
        XCTAssertNil(LiveCardKeeping.pick([], keptByMac: "B"))
    }

    func testOnlyTheMacsCardWaitsAndOnlyForItsOwnTime() {
        var keeping = LiveCardKeeping()
        // No card a while: nothing counted.
        XCTAssertFalse(keeping.endsWithNothing(nil, keptByMac: nil, now: t0))
        XCTAssertFalse(keeping.endsWithNothing(nil, keptByMac: "B", now: t0.addingTimeInterval(31)))
        // Then B, the Mac's, with nothing: its own 30 s from now (review #2060 ①).
        XCTAssertFalse(keeping.endsWithNothing("B", keptByMac: "B", now: t0.addingTimeInterval(32)))
        XCTAssertFalse(keeping.endsWithNothing("B", keptByMac: "B", now: t0.addingTimeInterval(61.9)))
        XCTAssertTrue(keeping.endsWithNothing("B", keptByMac: "B", now: t0.addingTimeInterval(62)))
    }

    func testAnotherCardCountsAnew() {
        var keeping = LiveCardKeeping()
        XCTAssertFalse(keeping.endsWithNothing("A", keptByMac: "A", now: t0))
        // A gave way to B: B's time starts when B is first seen with nothing.
        XCTAssertFalse(keeping.endsWithNothing("B", keptByMac: "B", now: t0.addingTimeInterval(25)))
        XCTAssertFalse(keeping.endsWithNothing("B", keptByMac: "B", now: t0.addingTimeInterval(54)))
        XCTAssertTrue(keeping.endsWithNothing("B", keptByMac: "B", now: t0.addingTimeInterval(55)))
    }

    func testSomethingShownStartsOverAndOthersEndAtOnce() {
        var keeping = LiveCardKeeping()
        XCTAssertFalse(keeping.endsWithNothing("B", keptByMac: "B", now: t0))
        keeping.showing()
        XCTAssertFalse(keeping.endsWithNothing("B", keptByMac: "B", now: t0.addingTimeInterval(40)), "counted from now")
        // The app's own card, or one the Mac has not said it keeps: ended at once.
        XCTAssertTrue(keeping.endsWithNothing("A", keptByMac: "B", now: t0.addingTimeInterval(41)))
        XCTAssertTrue(keeping.endsWithNothing("A", keptByMac: nil, now: t0.addingTimeInterval(41)))
        // Its time is not B's: B counts anew.
        XCTAssertFalse(keeping.endsWithNothing("B", keptByMac: "B", now: t0.addingTimeInterval(42)))
    }
}
