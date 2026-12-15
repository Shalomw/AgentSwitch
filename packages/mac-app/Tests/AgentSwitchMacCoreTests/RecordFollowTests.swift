import XCTest
@testable import AgentSwitchMacCore

/// A pane's simple view and the record it follows as the terminals' list speaks of its terminal (lead #2539: an agy or
/// Codex terminal just opened has no session before its first message, and the pane spun for good).
final class RecordFollowTests: XCTestCase {
    /// What a pane holds after turning from another terminal: nothing followed, the other's harness still there.
    private func turned(to listed: String?, harness: String, from before: String = "claude-code") -> RecordFollow {
        .step(newTerminal: true, told: nil, followed: nil, followedHarness: before, listed: listed, listedHarness: harness)
    }

    func testATerminalWithNoSessionYetIsReadAtOnce() {
        for agent in ["agy", "codex"] {
            XCTAssertEqual(turned(to: nil, harness: agent), .begin(harness: agent, session: nil), agent)
            // From a terminal of the same agent too: nothing compared is new, and it still begins.
            XCTAssertEqual(turned(to: nil, harness: agent, from: agent), .begin(harness: agent, session: nil), agent)
        }
    }

    func testATerminalWithASessionBeginsIt() {
        XCTAssertEqual(turned(to: "s1", harness: "claude-code"), .begin(harness: "claude-code", session: "s1"))
    }

    func testItsFirstSessionNamedLaterBegins() {
        XCTAssertEqual(RecordFollow.step(newTerminal: false, told: nil, followed: nil, followedHarness: "codex", listed: "s1", listedHarness: "codex"),
                       .begin(harness: "codex", session: "s1"))
    }

    func testNothingNewKeepsIt() {
        XCTAssertEqual(RecordFollow.step(newTerminal: false, told: nil, followed: "s1", followedHarness: "codex", listed: "s1", listedHarness: "codex"), .keep)
        XCTAssertEqual(RecordFollow.step(newTerminal: false, told: nil, followed: nil, followedHarness: "agy", listed: nil, listedHarness: "agy"), .keep)
    }

    /// The record's stream named a new session (a `/clear`): the list, a few seconds behind, does not take it back.
    func testTheStreamsSessionOutranksTheListBehindIt() {
        XCTAssertEqual(RecordFollow.step(newTerminal: false, told: "s2", followed: "s2", followedHarness: "claude-code", listed: "s1", listedHarness: "claude-code"), .keep)
        XCTAssertEqual(RecordFollow.step(newTerminal: false, told: "s2", followed: "s2", followedHarness: "claude-code", listed: "s2", listedHarness: "claude-code"), .keep)
    }
}
