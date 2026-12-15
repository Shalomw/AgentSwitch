import XCTest
@testable import AgentSwitchMacCore

/// Who is answering now, as the line over the box says it and as each face at the timeline's end is read aloud
/// (user #2442: the faces open their member's card; review #2444: each its own).
final class RoomTypingTests: XCTestCase {
    func testTheLineNamesUpToThreeThenCounts() {
        XCTAssertNil(RoomTyping.line([]))
        XCTAssertEqual(RoomTyping.line(["alpha"]), "@alpha 正在输入…")
        XCTAssertEqual(RoomTyping.line(["alpha", "beta"]), "@alpha、@beta 都在输入…")
        XCTAssertEqual(RoomTyping.line(["alpha", "beta", "gamma"]), "@alpha、@beta、@gamma 都在输入…")
        XCTAssertEqual(RoomTyping.line(["alpha", "beta", "gamma", "delta"]), "@alpha、@beta 等 4 人都在输入…")
    }

    func testEachFaceSaysWhoAndThatItOpensTheCard() {
        XCTAssertEqual(RoomTyping.face("alpha"), "@alpha 正在输入，查看成员详情")
        // Two answering at once: two faces, each read as its own member, neither as the line of both.
        let faces = ["alpha", "beta"].map(RoomTyping.face)
        XCTAssertEqual(Set(faces).count, 2)
        XCTAssertTrue(faces[1].hasPrefix("@beta "))
        XCTAssertFalse(faces.contains(RoomTyping.line(["alpha", "beta"])!))
    }

    func testTheFaceSentenceHasNoFullStop() {
        // docs/ui-v0.md §7 and user #1793: no 。 in what the Mac shows or reads.
        XCTAssertFalse(RoomTyping.face("alpha").contains("。"))
    }
}
