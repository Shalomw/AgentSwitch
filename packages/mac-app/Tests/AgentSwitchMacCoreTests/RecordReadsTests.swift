import XCTest
@testable import AgentSwitchMacCore

/// A pane's record read one page at a time, started over with each session (review #2552).
@MainActor
final class RecordReadsTests: XCTestCase {
    /// Readings held until let through; each says what it was told about being current when it ends.
    @MainActor final class Pages {
        private(set) var started: [String] = []
        private(set) var took: [String: Bool] = [:]
        private var waiting: [String: CheckedContinuation<Void, Never>] = [:]

        func reading(_ name: String) -> @MainActor (@escaping @MainActor () -> Bool) async -> Void {
            { current in
                self.started.append(name)
                await withCheckedContinuation { self.waiting[name] = $0 }
                self.took[name] = current()
            }
        }

        func letThrough(_ name: String) { waiting.removeValue(forKey: name)?.resume() }
        func open(_ name: String) -> Bool { waiting[name] != nil }
    }

    private func until(_ what: @autoclosure () -> Bool, _ line: UInt = #line) async {
        for _ in 0..<200 where !what() { await Task.yield() }
        XCTAssertTrue(what(), "never came", line: line)
    }

    func testOneAtATimeThenOnceMore() async {
        let reads = RecordReads(), pages = Pages()
        reads.ask(pages.reading("1"))
        await until(pages.open("1"))
        // Asked twice while it is on its way: read once more after it, not twice, and not before it ends.
        reads.ask(pages.reading("unused"))
        reads.ask(pages.reading("unused"))
        XCTAssertEqual(pages.started, ["1"])
        pages.letThrough("1")
        // The one read again is the first's reading, once more.
        await until(pages.started.count == 2)
        XCTAssertEqual(pages.started, ["1", "1"])
        pages.letThrough("1")
        await until(pages.took["1"] == true)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(pages.started.count, 2)
    }

    /// The auditor's: A slow, B's session named meanwhile — B is read at once, and A's late page is not taken.
    func testStartedOverTheNextIsReadAtOnceAndTheOneBeforeLetGo() async {
        let reads = RecordReads(), pages = Pages()
        reads.ask(pages.reading("A"))
        await until(pages.open("A"))
        reads.restart()
        reads.ask(pages.reading("B"))
        await until(pages.open("B"))
        XCTAssertEqual(pages.started, ["A", "B"], "B does not wait for A")
        pages.letThrough("A")
        await until(pages.took["A"] != nil)
        XCTAssertEqual(pages.took["A"], false, "A's page is of the round before")
        pages.letThrough("B")
        await until(pages.took["B"] != nil)
        XCTAssertEqual(pages.took["B"], true)
        // A asked again before the restart does not read again after it.
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(pages.started, ["A", "B"])
    }

    /// The auditor's (#2573): followed and stopped in the same breath — nothing is read for it.
    func testStartedOverBeforeItBeganNothingIsRead() async {
        let reads = RecordReads(), pages = Pages()
        reads.ask(pages.reading("P"))
        reads.restart()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(pages.started, [])
        reads.ask(pages.reading("B"))
        await until(pages.open("B"))
        pages.letThrough("B")
        await until(pages.took["B"] == true)
        XCTAssertEqual(pages.started, ["B"])
    }

    func testAnAskingOfTheRoundBeforeDoesNotReadAgainAfterIt() async {
        let reads = RecordReads(), pages = Pages()
        reads.ask(pages.reading("A"))
        await until(pages.open("A"))
        reads.ask(pages.reading("unused"))
        reads.restart()
        pages.letThrough("A")
        await until(pages.took["A"] != nil)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(pages.started, ["A"])
        // And the next asking reads.
        reads.ask(pages.reading("B"))
        await until(pages.open("B"))
        pages.letThrough("B")
        await until(pages.took["B"] == true)
    }
}
