import Foundation
import XCTest
@testable import AgentSwitchMacCore

/// The service's answers, each held until the test gives it (review #3545, #3546): calls that cross are put in the
/// order the test chooses, nothing timed.
private actor HeldCalls {
    private(set) var lines: [String] = []
    private var held: [Int: CheckedContinuation<(Data, HTTPURLResponse), Error>] = [:]

    func hold(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lines.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
        let number = lines.count
        return try await withCheckedThrowingContinuation { held[number] = $0 }
    }

    /// Call `number` (from 1) has been sent.
    func sent(_ number: Int) async -> Bool {
        for _ in 0..<100_000 {
            if held[number] != nil { return true }
            await Task.yield()
        }
        return false
    }

    func answer(_ number: Int, status: Int = 200, _ body: String) {
        let response = HTTPURLResponse(url: URL(string: "http://127.0.0.1/")!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        held.removeValue(forKey: number)?.resume(returning: (Data(body.utf8), response))
    }
}

private struct HeldTransport: HTTPTransport {
    let calls: HeldCalls
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { try await calls.hold(request) }
}

@MainActor
private final class Asked {
    var versions: [String] = []
}

@MainActor
final class ReleaseUpdatesTests: XCTestCase {
    private func state(_ phase: String, _ available: String = "1.5.24", staged: Bool = false) -> String {
        let also = staged ? #","staged":"\#(available)""# : ""
        return #"{"current":"1.5.23","supported":true,"phase":"\#(phase)","available":"\#(available)"\#(also)}"#
    }

    /// Until `condition` holds, the model's tasks running between looks.
    private func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100_000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    /// A model whose service offered 1.5.24 (call 1), asking with `asked`.
    private func offering(_ calls: HeldCalls, asked: Asked, inFront: Bool = true) async -> ReleaseUpdates {
        let updates = ReleaseUpdates(defaults: nil)
        updates.ready = { true }
        updates.client = { DaemonClient(port: 1, transport: HeldTransport(calls: calls)) }
        updates.confirm = { version in
            asked.versions.append(version)
            return false
        }
        updates.inFront = { inFront }
        let first = Task { await updates.refresh() }
        _ = await calls.sent(1)
        await calls.answer(1, state("checked"))
        await first.value
        XCTAssertEqual(updates.offer, "1.5.24")
        return updates
    }

    func testAnAnswerOvertakenByALaterCallsIsNotTaken() async {
        let calls = HeldCalls()
        let updates = await offering(calls, asked: Asked())
        // Settings opens (GET, slow), then Check for Updates; the check's answer comes first.
        let opened = Task { await updates.refresh() }
        _ = await calls.sent(2)
        updates.check()
        _ = await calls.sent(3)
        await calls.answer(3, state("checked", "1.5.25"))
        _ = await until { !updates.busy }
        await calls.answer(2, state("checked", "1.5.24"))
        await opened.value
        XCTAssertEqual(updates.offer, "1.5.25", "the older answer does not put 1.5.24 back")
        XCTAssertEqual(updates.state?.available, "1.5.25")
    }

    func testALaterAnswerClearsAnEarlierRefusal() async {
        let calls = HeldCalls()
        let updates = await offering(calls, asked: Asked())
        updates.autoCheck = false
        updates.start()
        updates.autoCheck = true
        updates.autoCheck = false
        updates.check()
        _ = await calls.sent(2)
        await calls.answer(2, status: 502, #"{"error":"old-check-error"}"#)
        _ = await until { !updates.busy }
        XCTAssertNotNil(updates.problem)
        // Turned on again: the look's answer comes, the old refusal goes with it.
        updates.autoCheck = true
        _ = await calls.sent(3)
        await calls.answer(3, state("checked", "1.5.25"))
        _ = await until { updates.state?.available == "1.5.25" }
        XCTAssertNil(updates.problem)
        XCTAssertEqual(updates.line?.text, "AgentSwitch 1.5.25 可以更新")
        XCTAssertEqual(updates.line?.bad, false)
        updates.autoCheck = false
    }

    func testSkippedOrTurnedOffWhileUpdateLooksNothingFollows() async {
        for (way, answer) in [("skip", "ready"), ("off", "ready"), ("skip", "checked"), ("off", "checked")] {
            let calls = HeldCalls()
            let asked = Asked()
            let updates = await offering(calls, asked: asked)
            updates.update()
            _ = await calls.sent(2)
            if way == "skip" { updates.skip() } else { updates.dontRemind() }
            await calls.answer(2, state(answer, staged: answer == "ready"))
            _ = await until { !updates.busy }
            XCTAssertEqual(asked.versions, [], "\(way), \(answer): not asked to install")
            let lines = await calls.lines
            XCTAssertEqual(lines.count, 2, "\(way), \(answer): no download asked for — \(lines)")
            XCTAssertNil(updates.line, "\(way): the strip is gone")
        }
    }

    func testAVerifiedReleaseIsAskedForInFrontAndWaitsBehind() async {
        for inFront in [true, false] {
            let calls = HeldCalls()
            let asked = Asked()
            let updates = await offering(calls, asked: asked, inFront: inFront)
            updates.update()
            _ = await calls.sent(2)
            // Downloaded elsewhere already (Settings, another node's update sheet).
            await calls.answer(2, state("ready", staged: true))
            _ = await until { !updates.busy }
            XCTAssertEqual(asked.versions, inFront ? ["1.5.24"] : [], "in front: \(inFront)")
            XCTAssertTrue(updates.readyToInstall)
            XCTAssertEqual(updates.line?.text, "AgentSwitch 1.5.24 已下载并校验，可以安装")
            let lines = await calls.lines
            XCTAssertEqual(lines, ["GET /update/release", "POST /update/release/check"], "cancelled: nothing installed")
        }
    }

    func testUpdateDownloadsAfterLookingAgain() async {
        let calls = HeldCalls()
        let updates = await offering(calls, asked: Asked())
        updates.update()
        _ = await calls.sent(2)
        await calls.answer(2, state("checked"))
        _ = await calls.sent(3)
        // Answered as done at once: nothing is left following a download after the test.
        await calls.answer(3, state("ready", staged: true))
        _ = await until { !updates.busy }
        let lines = await calls.lines
        XCTAssertEqual(lines, ["GET /update/release", "POST /update/release/check", "POST /update/release/prepare"])
        XCTAssertTrue(updates.readyToInstall)
    }
}
