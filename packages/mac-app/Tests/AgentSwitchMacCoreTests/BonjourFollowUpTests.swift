import XCTest
@testable import AgentSwitchMacCore

/// After `Blocked` (user #3599, lead #3600–#3606): the app looks for its own service, sooner first, then once a
/// minute, and registers anew only once a whole minute went by without it.
final class BonjourFollowUpTests: XCTestCase {
    func testLooksSoonerFirstThenOnceAMinuteAndRegistersAnewOnlyAfterAWholeMinute() {
        var plan = BonjourFollowUp()
        var waits = [plan.firstWait]
        var anew: [Bool] = []
        for _ in 0..<7 {
            let next = plan.missed()
            waits.append(next.wait)
            anew.append(next.registerAnew)
        }
        XCTAssertEqual(waits, [5, 10, 20, 40, 60, 60, 60, 60])
        // Not while the looks come sooner than a minute: the phones would see it go and come back.
        XCTAssertEqual(anew, [false, false, false, false, true, true, true])
    }

    func testOnlyItsOwnServiceSaysPublished() {
        let mine = BonjourRecord.Advertisement(name: "AgentSwitch on Mac mini", port: 4713, txt: [:])
        XCTAssertTrue(BonjourFollowUp.isOurs(name: "AgentSwitch on Mac mini", port: 4713, of: mine))
        // Another Mac on the network, or this one's earlier port.
        XCTAssertFalse(BonjourFollowUp.isOurs(name: "AgentSwitch on MacBook", port: 4713, of: mine))
        XCTAssertFalse(BonjourFollowUp.isOurs(name: "AgentSwitch on Mac mini", port: 4714, of: mine))
        XCTAssertEqual(BonjourFollowUp.published(port: 4713), StatusLine("Published · Port 4713", .ok))
        XCTAssertEqual(BonjourFollowUp.blocked.level, .warning)
    }
}
