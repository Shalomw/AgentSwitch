import XCTest
@testable import AgentSwitchMacCore

/// Where a profile's models stand, said before Turn All On / Turn All Off in Models for Admins (lead #2498).
final class RoomModelsStandingTests: XCTestCase {
    func testAllOnSomeOnAllOff() {
        XCTAssertEqual(RoomModels.standing(on: 8, of: 8), "8 个全开")
        XCTAssertEqual(RoomModels.standing(on: 5, of: 8), "开了 5 个，共 8 个")
        XCTAssertEqual(RoomModels.standing(on: 0, of: 8), "8 个全关")
        XCTAssertEqual(RoomModels.standing(on: 1, of: 1), "1 个全开")
    }

    func testNoneToListSaysNothing() {
        XCTAssertNil(RoomModels.standing(on: 0, of: 0))
    }

    func testNoFullStop() {
        // docs/ui-v0.md §7 and user #1793.
        for on in 0...3 { XCTAssertFalse(RoomModels.standing(on: on, of: 3)!.contains("。")) }
    }
}
