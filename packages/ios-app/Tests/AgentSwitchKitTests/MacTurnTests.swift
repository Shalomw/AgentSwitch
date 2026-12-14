import XCTest
@testable import AgentSwitchKit

/// Review #1037 §5: Mac A slow, Mac B chosen and fast, A's answer last — only B's is kept, success or failure.
@MainActor
final class MacTurnTests: XCTestCase {
    func testALateAnswerFromTheMacBeforeIsDropped() async {
        let turn = MacTurn()
        var list: [String] = []
        var error: String?
        var answerA: CheckedContinuation<Result<String, Error>, Never>?

        func act(_ answer: @escaping () async -> Result<String, Error>) async {
            let ticket = turn.ticket
            let got = await answer()
            guard turn.isNow(ticket) else { return }
            switch got {
            case .success(let v): list.append(v)
            case .failure(let e): error = "\(e)"
            }
        }

        let a = Task { await act { await withCheckedContinuation { answerA = $0 } } }
        while answerA == nil { await Task.yield() }
        turn.next()                                       // Mac B chosen
        await act { .success("B") }                       // B answers at once
        answerA?.resume(returning: .success("A"))         // A's comes last
        await a.value
        XCTAssertEqual(list, ["B"])

        answerA = nil
        let failing = Task { await act { await withCheckedContinuation { answerA = $0 } } }
        while answerA == nil { await Task.yield() }
        turn.next()
        answerA?.resume(returning: .failure(URLError(.timedOut)))
        await failing.value
        XCTAssertNil(error, "nor its failure")
        XCTAssertFalse(turn.isNow(0))
        XCTAssertTrue(turn.isNow(turn.ticket))
    }

    /// A room read in the order asked (review #1251, #1276): an answer to an earlier one — new, unchanged, gone or an
    /// error — after a later one was taken changes nothing; a later one after an earlier error still counts.
    func testReadingsAreTakenInTheOrderAsked() {
        var order = ReadOrder()
        let old = order.ask()
        let new = order.ask()
        XCTAssertTrue(order.take(new), "the later one answered first")
        XCTAssertFalse(order.take(old), "the earlier one, late: its 404 closes nothing, its error says nothing")
        let third = order.ask()
        let fourth = order.ask()
        XCTAssertTrue(order.take(third), "an error, taken in its turn")
        XCTAssertTrue(order.take(fourth))
        XCTAssertFalse(order.take(fourth), "not taken twice")
    }
}
