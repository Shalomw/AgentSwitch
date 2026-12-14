@testable import AgentSwitchKit
import XCTest

/// The phone's 「正在安装」 ends once the Mac tells how the install went (review #965).
final class MacUpdateTests: XCTestCase {
    func testAnInstallEndsWithTheMacsNewOutcomeOrAnotherVersion() throws {
        let refused = UpdateOutcome(ok: false, from: "1.5.11", to: "1.5.12", reason: "旧包在用", at: 1_000)
        let before = AppUpdateInfo(running: "1.5.11", staged: "1.5.12", last: refused)
        XCTAssertFalse(before.settles(before), "nothing new yet: still installing")
        XCTAssertFalse(AppUpdateInfo(running: nil, staged: nil, last: refused).settles(before), "the Mac restarting says nothing")
        // Refused again for the same reason: a new outcome, by its time.
        let again = UpdateOutcome(ok: false, from: "1.5.11", to: "1.5.12", reason: "旧包在用", at: 2_000)
        XCTAssertTrue(AppUpdateInfo(running: "1.5.11", staged: "1.5.12", last: again).settles(before))
        XCTAssertTrue(AppUpdateInfo(running: "1.5.12", staged: nil, last: refused).settles(before), "another version runs")
        XCTAssertTrue(AppUpdateInfo(running: "1.5.11", staged: "1.5.12", last: UpdateOutcome(ok: true)).settles(AppUpdateInfo(running: "1.5.11", staged: "1.5.12", last: nil)))
        // `at` is read; a Mac that does not say it still decodes.
        let said = try JSONDecoder().decode(AppUpdateInfo.self, from: Data(#"{"running":"1.5.12","staged":null,"last":{"ok":false,"reverted":true,"from":"a","to":"b","at":5,"reason":"x"}}"#.utf8))
        XCTAssertEqual(said.last?.at, 5)
        XCTAssertNil(try JSONDecoder().decode(UpdateOutcome.self, from: Data(#"{"ok":true,"reverted":false,"from":"","to":"","reason":""}"#.utf8)).at)
    }
}
