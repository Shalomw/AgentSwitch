import XCTest
@testable import AgentSwitchMacCore

/// The newest release offered in the window and the menu (lead #3512).
final class ReleaseOfferTests: XCTestCase {
    private func state(_ json: String) throws -> NodeReleaseUpdate {
        try JSONDecoder().decode(NodeReleaseUpdate.self, from: Data(json.utf8))
    }

    func testANewerReleaseIsOfferedUnlessSkipped() throws {
        let found = try state(#"{"current":"1.5.23","supported":true,"phase":"checked","available":"1.5.24"}"#)
        XCTAssertEqual(ReleaseOffer.offered(found, skipped: nil), "1.5.24")
        XCTAssertNil(ReleaseOffer.offered(found, skipped: "1.5.24"), "the skipped version stays quiet")
        XCTAssertNil(ReleaseOffer.offered(found, skipped: "1.5.30"), "so does one older than the skipped")
        XCTAssertEqual(ReleaseOffer.offered(found, skipped: "1.5.23"), "1.5.24", "a newer one than the skipped is offered again")
        XCTAssertEqual(ReleaseOffer.offered(found, skipped: "not a version"), "1.5.24")
    }

    func testNothingIsOfferedWithoutANewerReleaseThisMacCanInstall() throws {
        XCTAssertNil(ReleaseOffer.offered(nil, skipped: nil))
        XCTAssertNil(ReleaseOffer.offered(try state(#"{"current":"1.5.23","supported":true,"phase":"checked"}"#), skipped: nil))
        let unsupported = try state(#"{"current":"1.5.23","supported":false,"reason":"x","phase":"checked","available":"1.5.24"}"#)
        XCTAssertNil(ReleaseOffer.offered(unsupported, skipped: nil), "not run from the app: nothing to install")
    }

    func testTheLineFollowsTheService() throws {
        func line(_ json: String, problem: String? = nil) throws -> ReleaseOffer.Line {
            ReleaseOffer.line(try state(json), offered: "1.5.24", problem: problem)
        }
        let checked = try line(#"{"current":"1.5.23","supported":true,"phase":"checked","available":"1.5.24"}"#)
        XCTAssertEqual(checked.text, "AgentSwitch 1.5.24 可以更新")
        XCTAssertTrue(checked.actionable)
        let downloading = try line(#"{"current":"1.5.23","supported":true,"phase":"downloading","available":"1.5.24"}"#)
        XCTAssertFalse(downloading.actionable)
        XCTAssertTrue(downloading.busy)
        let ready = try line(#"{"current":"1.5.23","supported":true,"phase":"ready","available":"1.5.24","staged":"1.5.24"}"#)
        XCTAssertEqual(ready.text, "AgentSwitch 1.5.24 已下载并校验，可以安装")
        XCTAssertTrue(ready.actionable)
        let failed = try line(#"{"current":"1.5.23","supported":true,"phase":"failed","available":"1.5.24","error":"校验不符"}"#)
        XCTAssertEqual(failed.text, "AgentSwitch 1.5.24 下载失败：校验不符")
        XCTAssertTrue(failed.bad)
        XCTAssertTrue(failed.actionable, "Update… tries again")
        let refused = try line(#"{"current":"1.5.23","supported":true,"phase":"checked","available":"1.5.24"}"#, problem: "更新正在进行")
        XCTAssertTrue(refused.bad)
        XCTAssertTrue(refused.actionable)
        XCTAssertFalse(try line(#"{"current":"1.5.23","supported":true,"phase":"installing","available":"1.5.24","staged":"1.5.24"}"#).actionable)
        // No full stop anywhere (user #1793).
        for text in [checked.text, downloading.text, ready.text, failed.text, refused.text] { XCTAssertFalse(text.contains("。"), text) }
    }
}
