import XCTest
@testable import AgentSwitchMacCore

/// After `Blocked` (user #3599, lead #3600–#3606): the app looks for its own service, sooner first, then once a
/// minute, and registers anew only once a whole minute went by without it.
final class BonjourFollowUpTests: XCTestCase {
    /// A TXT record's bytes as they come off the network: each field a length byte and its text.
    private func record(_ fields: [String]) -> Data {
        var data = Data()
        for field in fields {
            data.append(UInt8(field.utf8.count))
            data.append(contentsOf: Array(field.utf8))
        }
        return data
    }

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
        let fp = String(repeating: "a", count: 64)
        let mine = BonjourRecord.Advertisement(name: "AgentSwitch on Mac mini", port: 4713, txt: BonjourRecord.txt(fingerprint: fp)!)
        let name = "AgentSwitch on Mac mini"
        let same = record(["v=1", "fp=aaaaaaaaaaaaaaaa"])
        XCTAssertTrue(BonjourFollowUp.isOurs(name: name, port: 4713, txtRecord: same, of: mine))
        // Another Mac on the network, or this one's earlier port.
        XCTAssertFalse(BonjourFollowUp.isOurs(name: "AgentSwitch on MacBook", port: 4713, txtRecord: same, of: mine))
        XCTAssertFalse(BonjourFollowUp.isOurs(name: name, port: 4714, txtRecord: same, of: mine))
        // Review #3609: another Mac of the same name on the same port, published while this one is blocked.
        XCTAssertFalse(BonjourFollowUp.isOurs(name: name, port: 4713, txtRecord: record(["v=1", "fp=bbbbbbbbbbbbbbbb"]), of: mine))
        XCTAssertFalse(BonjourFollowUp.isOurs(name: name, port: 4713, txtRecord: nil, of: mine))
        XCTAssertFalse(BonjourFollowUp.isOurs(name: name, port: 4713, txtRecord: record(["v=1"]), of: mine))
        // Review #3613: `fp` with no value (NSNull from Foundation), an empty one, an empty record, bytes that do
        // not parse: not its own, and no crash.
        for odd in [record(["v=1", "fp"]), record(["fp="]), Data(), Data([0]), Data([200, 1, 2])] {
            XCTAssertFalse(BonjourFollowUp.isOurs(name: name, port: 4713, txtRecord: odd, of: mine), "\(Array(odd))")
        }
        XCTAssertEqual(BonjourFollowUp.published(port: 4713), StatusLine("Published · Port 4713", .ok))
        XCTAssertEqual(BonjourFollowUp.blocked.level, .warning)
    }
}
