import XCTest
@testable import AgentSwitchMacCore

/// `Continue As` for a whole profile (`POST /terminals/continue-as`): listed first, then moved once confirmed.
final class ProfileContinueAsTests: XCTestCase {
    private func body(_ request: URLRequest) -> [String: Any] {
        (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    }

    func testThePlanAsksWithoutConfirmingAndReadsWhatMovesAndWhatStays() async throws {
        let stub = StubTransport { _ in
            (200, #"{"moves":[{"id":"t1","name":"api"}],"skipped":[{"id":"t2","name":"web","reason":"正在干活"}],"confirm":"这些终端会结束当前进程"}"#)
        }
        let plan = try await DaemonClient(port: 1, transport: stub).continueAsPlan(harness: "claude-code", from: "default", to: "a1b2c3")
        XCTAssertEqual(plan, ContinueAsPlan(moves: [.init("t1", "api")], skipped: [.init("t2", "web", "正在干活")], confirm: "这些终端会结束当前进程"))
        let request = try XCTUnwrap(stub.requests.first)
        XCTAssertEqual("\(request.httpMethod!) \(request.url!.path)", "POST /terminals/continue-as")
        // Strict on the service's side: nothing it does not take, and no `confirmed` till the user has.
        XCTAssertEqual(Set(body(request).keys), ["harness", "from", "to"])
        XCTAssertEqual(body(request)["to"] as? String, "a1b2c3")
    }

    func testConfirmedSendsTheListedIdsAndWaitsLongEnoughForEach() async throws {
        let stub = StubTransport { _ in
            (200, #"{"results":[{"id":"t1","name":"api","ok":true,"terminal":"t9"},{"id":"t3","name":"docs","ok":false,"error":"在等你回答"}]}"#)
        }
        let results = try await DaemonClient(port: 1, transport: stub).continueAs(harness: "codex", from: "a1b2c3", to: "default", ids: ["t1", "t3"])
        XCTAssertEqual(results, [ContinueAsResult(id: "t1", name: "api", ok: true, terminal: "t9"),
                                 ContinueAsResult(id: "t3", name: "docs", ok: false, error: "在等你回答")])
        let request = try XCTUnwrap(stub.requests.first)
        XCTAssertEqual(body(request)["confirmed"] as? Bool, true)
        XCTAssertEqual(body(request)["ids"] as? [String], ["t1", "t3"])
        // Two terminals, each up to 15 s to be ready besides stopping the old: far past the session's 5 s.
        XCTAssertEqual(request.timeoutInterval, 90)
        XCTAssertGreaterThanOrEqual(ContinueAsWords.timeout(count: 10), 10 * 15 + 30)
    }

    func testABatchAlreadyRunningIsSaidInTheServicesWords() async {
        let stub = StubTransport { _ in (409, #"{"error":"上一批还在切换，请稍后重试。"}"#) }
        do { _ = try await DaemonClient(port: 1, transport: stub).continueAs(harness: "codex", from: "a", to: "default", ids: ["t1"]); XCTFail() } catch {
            XCTAssertEqual((error as? DaemonError)?.reason, "上一批还在切换，请稍后重试。")
        }
    }

    func testSummary() {
        let ok = ContinueAsResult(id: "a", name: "a", ok: true, terminal: "b"), no = ContinueAsResult(id: "c", name: "c", ok: false, error: "x")
        XCTAssertEqual(ContinueAsWords.summary([ok]), "1 个终端已切换")
        XCTAssertEqual(ContinueAsWords.summary([ok, ok]), "2 个终端已切换")
        XCTAssertEqual(ContinueAsWords.summary([no]), "没有切换，旧终端留着")
        XCTAssertEqual(ContinueAsWords.summary([no, no]), "2 个都没有切换，旧终端都留着")
        XCTAssertEqual(ContinueAsWords.summary([ok, no]), "1 个已切换，1 个没有切换，没切换的留着旧终端")
    }

    func testPanesShowingAMovedTerminalShowTheNewOne() throws {
        // Three panes: t1 moved, t2 failed (not in `moved`), and an empty one.
        var root = TerminalPanes.single("t1")
        root = try XCTUnwrap(TerminalPanes.split(root, 1, .right, "t2")).root
        root = try XCTUnwrap(TerminalPanes.split(root, 1, .bottom)).root
        let next = TerminalPanes.replacing(root, ["t1": "n1", "t9": "n9"])
        XCTAssertEqual(TerminalPanes.panes(of: next).map(\.term), ["n1", nil, "t2"])
        XCTAssertEqual(TerminalPanes.panes(of: next).map(\.id), TerminalPanes.panes(of: root).map(\.id))
        XCTAssertEqual(TerminalPanes.replacing(root, [:]), root)
    }
}
