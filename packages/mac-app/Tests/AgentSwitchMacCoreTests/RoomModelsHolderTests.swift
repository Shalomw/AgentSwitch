import XCTest
@testable import AgentSwitchMacCore

/// Models for Admins read and changed on the node shown only (review #2538: node A's late list shown over node B's,
/// and Turn All Off then sent A's model ids to B).
@MainActor
final class RoomModelsHolderTests: XCTestCase {
    /// Calls held until answered, in the order they were made.
    @MainActor final class Held<T: Sendable> {
        private(set) var calls = 0
        private var waiting: [CheckedContinuation<T, Error>] = []
        var open: Int { waiting.count }

        func call() async throws -> T {
            calls += 1
            return try await withCheckedThrowingContinuation { waiting.append($0) }
        }

        func answer(_ result: Result<T, Error>, at index: Int = 0) { waiting.remove(at: index).resume(with: result) }
    }

    private func until(_ what: @autoclosure () -> Bool, _ line: UInt = #line) async {
        for _ in 0..<200 where !what() { await Task.yield() }
        XCTAssertTrue(what(), "never came", line: line)
    }

    /// One agent, one profile `p`, the models given; `off` of them off.
    private func list(_ models: [String], off: [String] = []) -> RoomModels {
        let json = """
        {"agents":{"claude-code":{"models":[\(models.map { #"{"id":"\#($0)","name":"\#($0)"}"# }.joined(separator: ","))],"current":"p",
        "profiles":[{"id":"p","name":"Default","off":[\(off.map { #""\#($0)""# }.joined(separator: ","))]}]}}}
        """
        return try! JSONDecoder().decode(RoomModels.self, from: Data(json.utf8))
    }

    private func profile(_ holder: RoomModelsHolder) -> RoomModels.Profile? { holder.list?.agents["claude-code"]?.profiles.first }

    /// The auditor's: A read slowly, B opened meanwhile; A's answer is not shown, and Turn All Off sends B's ids to B.
    func testANodeLeftsLateListIsNotShownNorChanged() async {
        let holder = RoomModelsHolder(), readA = Held<RoomModels>()
        let a = Task { await holder.load("a", read: readA.call) }
        await until(readA.open == 1)
        holder.clear()
        await holder.load("b") { self.list(["b-opus", "b-sonnet"]) }
        readA.answer(.success(list(["a-opus", "a-sonnet"])))
        await a.value
        XCTAssertEqual(profile(holder)?.models(holder.list!.agents["claude-code"]!).map(\.id), ["b-opus", "b-sonnet"])

        var sent: [String: [String]] = [:]
        let shownModels = holder.list!.agents["claude-code"]!.models
        holder.set(on: "b", agent: "claude-code", profile: "p", off: { _ in shownModels.map(\.id) },
                   write: { sent["b"] = $0 }, read: { self.list(["b-opus", "b-sonnet"], off: ["b-opus", "b-sonnet"]) })
        // Asked of a node not shown: not sent anywhere.
        holder.set(on: "a", agent: "claude-code", profile: "p", off: { _ in ["a-opus"] }, write: { sent["a"] = $0 }, read: { self.list([]) })
        await until(self.profile(holder)?.off.count == 2)
        XCTAssertEqual(sent, ["b": ["b-opus", "b-sonnet"]])
    }

    func testAFailureOfANodeLeftSaysNothing() async {
        let holder = RoomModelsHolder(), readA = Held<RoomModels>()
        var said: [String] = []
        let a = Task { await holder.load("a", read: readA.call, failed: { said.append("\($0)") }) }
        await until(readA.open == 1)
        holder.clear()
        await holder.load("b") { self.list(["opus"]) }
        readA.answer(.failure(DaemonError.unreachable("gone")))
        await a.value
        XCTAssertEqual(said, [])
        XCTAssertNotNil(holder.list)
    }

    /// Two clicks before the first is answered: the second is worked out from what the first left, not from the list
    /// both were clicked on (else the first change is undone).
    func testChangesGoOneAfterAnotherEachFromWhatTheOneBeforeLeft() async {
        let holder = RoomModelsHolder(), write = Held<Void>(), read = Held<RoomModels>()
        await holder.load("") { self.list(["opus", "sonnet", "haiku"]) }
        var sent: [[String]] = []
        func toggleOff(_ model: String) {
            holder.set(on: "", agent: "claude-code", profile: "p", off: { now in (now?.off ?? []) + [model] },
                       write: { sent.append($0); try await write.call() }, read: read.call)
        }
        toggleOff("opus")
        toggleOff("sonnet")
        await until(write.open == 1)
        await Task.yield()
        XCTAssertEqual(sent, [["opus"]], "the second waits for the first")
        write.answer(.success(()))
        await until(read.open == 1)
        read.answer(.success(list(["opus", "sonnet", "haiku"], off: ["opus"])))
        await until(write.open == 1)
        XCTAssertEqual(sent, [["opus"], ["opus", "sonnet"]])
        write.answer(.success(()))
        await until(read.open == 1)
        read.answer(.success(list(["opus", "sonnet", "haiku"], off: ["opus", "sonnet"])))
        await until(self.profile(holder)?.off == ["opus", "sonnet"])
    }

    /// The window opened again while a change is on its way: the list is read after it, and a read asked before a
    /// change answers too late to be shown.
    func testAReadWaitsForTheChangeOnItsWay() async {
        let holder = RoomModelsHolder(), write = Held<Void>(), read = Held<RoomModels>()
        await holder.load("") { self.list(["opus"]) }
        holder.set(on: "", agent: "claude-code", profile: "p", off: { _ in ["opus"] }, write: { _ in try await write.call() }, read: { self.list(["opus"], off: ["opus"]) })
        await until(write.open == 1)
        holder.clear()
        XCTAssertNil(holder.list)
        let again = Task { await holder.load("", read: read.call) }
        await Task.yield()
        XCTAssertEqual(read.calls, 0, "not read before the change is answered")
        write.answer(.success(()))
        await until(read.open == 1)
        read.answer(.success(list(["opus"], off: ["opus"])))
        await again.value
        XCTAssertEqual(profile(holder)?.off, ["opus"])
    }

    func testAReadAskedBeforeAChangeIsNotShownOverIt() async {
        let holder = RoomModelsHolder(), early = Held<RoomModels>()
        await holder.load("") { self.list(["opus"]) }
        let first = Task { await holder.load("", read: early.call) }
        await until(early.open == 1)
        holder.set(on: "", agent: "claude-code", profile: "p", off: { _ in ["opus"] }, write: { _ in }, read: { self.list(["opus"], off: ["opus"]) })
        await until(self.profile(holder)?.off == ["opus"])
        early.answer(.success(list(["opus"])))
        await first.value
        XCTAssertEqual(profile(holder)?.off, ["opus"])
    }
}
