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

    /// One agent, one profile `p` (none: `profile` false), the models given; `off` of them off.
    private func list(_ models: [String], off: [String] = [], profile: Bool = true) -> RoomModels {
        let p = #"{"id":"p","name":"Default","off":[\#(off.map { #""\#($0)""# }.joined(separator: ","))]}"#
        let json = """
        {"agents":{"claude-code":{"models":[\(models.map { #"{"id":"\#($0)","name":"\#($0)"}"# }.joined(separator: ","))],"current":"p",
        "profiles":[\(profile ? p : "")]}}}
        """
        return try! JSONDecoder().decode(RoomModels.self, from: Data(json.utf8))
    }

    private func profile(_ holder: RoomModelsHolder) -> RoomModels.Profile? { holder.list?.agents["claude-code"]?.profiles.first }

    /// A node's Models for Admins as its service keeps them: what is written is what is read after.
    @MainActor final class Node {
        let models: [String]
        var off: [String] = []
        /// The profile taken away on the node (by another screen, its file edited).
        var gone = false
        private(set) var sent: [[String]] = []
        let made: ([String], [String], Bool) -> RoomModels
        init(_ models: [String], made: @escaping ([String], [String], Bool) -> RoomModels) { self.models = models; self.made = made }
        func read() -> RoomModels { made(models, off, !gone) }
        func write(_ off: [String]) { sent.append(off); self.off = off }
    }

    private func node(_ models: [String]) -> Node { Node(models) { self.list($0, off: $1, profile: $2) } }

    /// The page's single switch: one model off, from the profile as it stands on the node.
    private func turnOff(_ model: String, _ holder: RoomModelsHolder, on name: String = "",
                         write: @escaping @MainActor ([String]) async throws -> Void, read: @escaping @MainActor () async throws -> RoomModels,
                         failed: @escaping @MainActor (Error) -> Void = { _ in }) {
        holder.set(on: name, agent: "claude-code", profile: "p", off: { _, now in
            now.off.contains(model) ? now.off : now.off + [model]
        }, write: write, read: read, failed: failed)
    }

    /// The auditor's: A read slowly, B opened meanwhile; A's answer is not shown, and Turn All Off sends B's ids to B.
    func testANodeLeftsLateListIsNotShownNorChanged() async {
        let holder = RoomModelsHolder(), readA = Held<RoomModels>(), b = node(["b-opus", "b-sonnet"])
        let a = holder.load("a", read: readA.call)
        await until(readA.open == 1)
        holder.clear()
        await holder.load("b", read: b.read).value
        readA.answer(.success(list(["a-opus", "a-sonnet"])))
        await a.value
        XCTAssertEqual(profile(holder)?.models(holder.list!.agents["claude-code"]!).map(\.id), ["b-opus", "b-sonnet"])

        var sentA: [[String]] = []
        let shownModels = holder.list!.agents["claude-code"]!.models
        holder.set(on: "b", agent: "claude-code", profile: "p", off: { _, _ in shownModels.map(\.id) }, write: b.write, read: b.read)
        // Asked of a node not shown: not sent anywhere.
        holder.set(on: "a", agent: "claude-code", profile: "p", off: { _, _ in ["a-opus"] }, write: { sentA.append($0) }, read: { self.list([]) })
        await until(self.profile(holder)?.off.count == 2)
        XCTAssertEqual(b.sent, [["b-opus", "b-sonnet"]])
        XCTAssertEqual(sentA, [])
    }

    func testAFailureOfANodeLeftSaysNothing() async {
        let holder = RoomModelsHolder(), readA = Held<RoomModels>()
        var said: [String] = []
        let a = holder.load("a", read: readA.call, failed: { said.append("\($0)") })
        await until(readA.open == 1)
        holder.clear()
        await holder.load("b") { self.list(["opus"]) }.value
        readA.answer(.failure(DaemonError.unreachable("gone")))
        await a.value
        XCTAssertEqual(said, [])
        XCTAssertNotNil(holder.list)
    }

    /// The auditor's (#2569): a read asked, then another node opened before its task got to run — its answer is not
    /// taken, for the node, the clearing and the asking were settled when it was asked.
    func testAReadIsSettledWhenAskedNotWhenItRuns() async {
        let holder = RoomModelsHolder(), readB = Held<RoomModels>()
        let a = holder.load("a") { self.list(["a-opus"]) }
        holder.clear()
        let b = holder.load("b", read: readB.call)
        await a.value
        XCTAssertNil(holder.list, "A's list is not shown as B's")
        await until(readB.open == 1)
        readB.answer(.success(list(["b-opus"])))
        await b.value
        XCTAssertEqual(holder.list?.agents["claude-code"]?.models.map(\.id), ["b-opus"])
    }

    /// Two clicks before the first is answered: the second is worked out from what the first left, not from the list
    /// both were clicked on (else the first change is undone). The first reads the node before it is worked out.
    func testChangesGoOneAfterAnotherEachFromWhatTheOneBeforeLeft() async {
        let holder = RoomModelsHolder(), write = Held<Void>(), read = Held<RoomModels>()
        await holder.load("") { self.list(["opus", "sonnet", "haiku"]) }.value
        var sent: [[String]] = []
        for model in ["opus", "sonnet"] { turnOff(model, holder, write: { sent.append($0); try await write.call() }, read: read.call) }
        await until(read.open == 1)
        read.answer(.success(list(["opus", "sonnet", "haiku"])))
        await until(write.open == 1)
        await Task.yield()
        XCTAssertEqual(sent, [["opus"]], "the second waits for the first")
        write.answer(.success(()))
        await until(read.open == 1)
        read.answer(.success(list(["opus", "sonnet", "haiku"], off: ["opus"])))
        // What the first left is known: the second goes on from it without reading again.
        await until(write.open == 1)
        XCTAssertEqual(sent, [["opus"], ["opus", "sonnet"]])
        XCTAssertEqual(read.calls, 2)
        write.answer(.success(()))
        await until(read.open == 1)
        read.answer(.success(list(["opus", "sonnet", "haiku"], off: ["opus", "sonnet"])))
        await until(self.profile(holder)?.off == ["opus", "sonnet"])
    }

    /// The auditor's (#2568): Opus and Sonnet turned off one after the other, the first slow; meanwhile the Models
    /// window is opened again, or another node is opened. The second still goes on from what the first left, not from
    /// the list as clicked — Opus stays off.
    func testAChangeAfterOneWhoseListIsGoneGoesOnFromWhatItLeft() async {
        for meanwhile in ["opened again", "another node"] {
            let holder = RoomModelsHolder(), mac = node(["opus", "sonnet", "haiku"]), other = node(["b-opus"]), write = Held<Void>()
            await holder.load("", read: mac.read).value
            for model in ["opus", "sonnet"] { turnOff(model, holder, write: { mac.write($0); try await write.call() }, read: mac.read) }
            await until(write.open == 1)
            holder.clear()
            let shown = meanwhile == "another node" ? holder.load("b", read: other.read) : holder.load("", read: mac.read)
            write.answer(.success(()))
            await until(write.open == 1)
            XCTAssertEqual(mac.sent, [["opus"], ["opus", "sonnet"]], meanwhile)
            write.answer(.success(()))
            await shown.value
            if meanwhile == "opened again" {
                XCTAssertEqual(profile(holder)?.off, ["opus", "sonnet"], "read after the changes")
            } else {
                XCTAssertEqual(holder.list?.agents["claude-code"]?.models.map(\.id), ["b-opus"])
                XCTAssertEqual(other.sent, [])
            }
        }
    }

    /// The auditor's (#2568): the first change written but the read after it failed — not known what it left, so the
    /// second reads the node before it is worked out; a read that fails there sends nothing.
    func testAChangeAfterOneNotKnownReadsFirst() async {
        let holder = RoomModelsHolder(), mac = node(["opus", "sonnet", "haiku"]), read = Held<RoomModels>()
        await holder.load("", read: mac.read).value
        var said = 0
        for model in ["opus", "sonnet", "haiku"] { turnOff(model, holder, write: mac.write, read: read.call, failed: { _ in said += 1 }) }
        await until(read.open == 1)
        read.answer(.success(mac.read()))
        await until(read.open == 1)
        XCTAssertEqual(mac.sent, [["opus"]])
        read.answer(.failure(DaemonError.unreachable("gone")))   // the read after the first
        await until(read.open == 1)
        XCTAssertEqual(mac.sent, [["opus"]], "the second reads before it sends")
        read.answer(.success(mac.read()))
        await until(read.open == 1)
        XCTAssertEqual(mac.sent, [["opus"], ["opus", "sonnet"]])
        read.answer(.failure(DaemonError.unreachable("gone")))   // the read after the second
        await until(read.open == 1)
        read.answer(.failure(DaemonError.unreachable("gone")))   // the third's read before it: nothing sent
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(mac.sent, [["opus"], ["opus", "sonnet"]])
        XCTAssertEqual(said, 3)
        XCTAssertEqual(mac.off, ["opus", "sonnet"])
    }

    /// The auditor's (#2627): the profile taken away on the node meanwhile — found gone after the first change, or
    /// before any: nothing more is written (the service would make the profile again with those models alone), the
    /// list as it is is shown, and it is said; Turn All the same.
    func testAProfileGoneFromTheNodeIsNotWritten() async {
        let holder = RoomModelsHolder(), mac = node(["opus", "sonnet"]), write = Held<Void>()
        await holder.load("", read: mac.read).value
        var said: [Error] = []
        for model in ["opus", "sonnet"] { turnOff(model, holder, write: { mac.write($0); try await write.call() }, read: mac.read, failed: { said.append($0) }) }
        await until(write.open == 1)
        mac.gone = true
        write.answer(.success(()))
        await until(!said.isEmpty)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(mac.sent, [["opus"]])
        XCTAssertEqual(said.compactMap { $0 as? RoomModelsHolder.Gone }.count, 1)
        XCTAssertNil(profile(holder), "the list as it is, without the profile")
        while write.open > 0 { write.answer(.success(())) }

        // Gone before any change: not written either, nor Turn All.
        let other = node(["opus"])
        holder.clear()
        await holder.load("", read: other.read).value
        other.gone = true
        turnOff("opus", holder, write: other.write, read: other.read, failed: { said.append($0) })
        holder.set(on: "", agent: "claude-code", profile: "p", off: { _, _ in ["opus"] }, write: other.write, read: other.read, failed: { said.append($0) })
        await until(said.count == 3)
        XCTAssertEqual(other.sent, [])
    }

    /// The auditor's (#2719): Turn All Off clicked on [opus, sonnet] while the profile has haiku too by then — all three
    /// go off, the profile's models as they stand when it is sent.
    func testTurnAllOffTakesTheModelsAsTheyStand() async {
        let holder = RoomModelsHolder(), mac = node(["opus", "sonnet"])
        await holder.load("", read: mac.read).value
        let later = node(["opus", "sonnet", "haiku"])
        holder.set(on: "", agent: "claude-code", profile: "p", off: { entry, now in now.models(entry).map(\.id) }, write: mac.write, read: later.read)
        await until(!mac.sent.isEmpty)
        XCTAssertEqual(mac.sent, [["opus", "sonnet", "haiku"]])
    }

    /// One agent listing `agent`; profile `p` with its own list `own` (nil: the agent's) as `source` gave it, `off` off.
    private func listed(_ agent: [String], own: [String]?, off: [String], source: String = "profile") -> RoomModels {
        func ids(_ list: [String]) -> String { list.map { #"{"id":"\#($0)","name":"\#($0)"}"# }.joined(separator: ",") }
        let mine = own.map { #","models":[\#(ids($0))],"source":"\#(source)""# } ?? ""
        let json = """
        {"agents":{"claude-code":{"models":[\(ids(agent))],"current":"p",
        "profiles":[{"id":"p","name":"Default","off":[\(off.map { #""\#($0)""# }.joined(separator: ","))]\(mine)}]}}}
        """
        return try! JSONDecoder().decode(RoomModels.self, from: Data(json.utf8))
    }

    /// One change as the page makes it (`off` the page's), `shown` on screen, the node's list `now` by then: what is
    /// written, what is said, what is shown after.
    private func change(_ now: RoomModels, shown: RoomModels? = nil,
                        _ off: @escaping @MainActor (RoomModels.Agent, RoomModels.Profile) throws -> [String]) async -> (sent: [[String]], said: [RoomModels.Profile.Unchanged], shown: RoomModels?) {
        let holder = RoomModelsHolder()
        await holder.load("") { shown ?? now }.value
        var sent: [[String]] = [], said: [Error] = [], reads = 0
        holder.set(on: "", agent: "claude-code", profile: "p", off: off, write: { sent.append($0) }, read: { reads += 1; return now }, failed: { said.append($0) })
        await until(!said.isEmpty || reads == 2)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(said.count, said.compactMap { $0 as? RoomModels.Profile.Unchanged }.count, "\(said)")
        return (sent, said.compactMap { $0 as? RoomModels.Profile.Unchanged }, holder.list)
    }

    /// The auditor's (#2768): the address could not be asked (source "profile": only opus, the model the profile was
    /// given), sonnet off from before. Turn All Off keeps sonnet off with opus, Turn All On leaves it off too — neither
    /// turns on what the list cut short no longer has; with no model listed at all nothing is written.
    func testTurnAllChangesOnlyTheModelsListedNow() async {
        let cut = listed(["opus", "sonnet"], own: ["opus"], off: ["sonnet"])
        var got = await change(cut) { try $1.offAll(on: false, of: $0) }
        XCTAssertEqual(got.sent, [["sonnet", "opus"]])
        XCTAssertEqual(got.said, [])
        got = await change(listed(["opus", "sonnet"], own: ["opus"], off: ["sonnet", "opus"])) { try $1.offAll(on: true, of: $0) }
        XCTAssertEqual(got.sent, [["sonnet"]])

        let none = listed(["opus", "sonnet"], own: [], off: ["sonnet"])
        for on in [false, true] {
            got = await change(none, shown: cut) { try $1.offAll(on: on, of: $0) }
            XCTAssertEqual(got.sent, [])
            XCTAssertEqual(got.said, [.noneListed])
            XCTAssertEqual(got.shown, none, "the list as it stands")
        }

        // The agent's own list: all off, all on, as before.
        let mac = listed(["opus", "sonnet"], own: nil, off: ["sonnet", "sonnet"])
        got = await change(mac) { try $1.offAll(on: false, of: $0) }
        XCTAssertEqual(got.sent, [["sonnet", "opus"]])
        got = await change(mac) { try $1.offAll(on: true, of: $0) }
        XCTAssertEqual(got.sent, [[]])
    }

    /// The auditor's (#2720 left over, #2768): opus clicked while the node lists vendor1 and vendor2 by then — neither
    /// off nor on is written (the service would keep a gone id); the list as it stands is shown, and it is said.
    func testAModelNoLongerListedIsNotWritten() async {
        let shown = listed(["opus", "sonnet"], own: nil, off: [])
        let now = listed(["opus"], own: ["vendor1", "vendor2"], off: ["vendor2"], source: "vendor")
        for on in [false, true] {
            let got = await change(now, shown: shown) { try $1.off("opus", on: on, of: $0) }
            XCTAssertEqual(got.sent, [])
            XCTAssertEqual(got.said, [.modelGone])
            XCTAssertEqual(got.shown, now)
        }
        // One listed: off once, on taken out.
        var got = await change(now) { try $1.off("vendor2", on: false, of: $0) }
        XCTAssertEqual(got.sent, [["vendor2"]])
        got = await change(now) { try $1.off("vendor1", on: false, of: $0) }
        XCTAssertEqual(got.sent, [["vendor2", "vendor1"]])
        got = await change(now) { try $1.off("vendor2", on: true, of: $0) }
        XCTAssertEqual(got.sent, [[]])
    }

    /// More off than the service keeps (it would cut the rest, and they would stay on): not written, and said.
    func testMoreOffThanTheServiceKeepsIsNotWritten() async {
        let old = (0..<190).map { "old\($0)" }, now = (0..<20).map { "m\($0)" }
        var got = await change(listed(now, own: nil, off: old)) { try $1.offAll(on: false, of: $0) }
        XCTAssertEqual(got.sent, [])
        XCTAssertEqual(got.said, [.tooMany])
        got = await change(listed(now, own: nil, off: Array(old.prefix(180)))) { try $1.offAll(on: false, of: $0) }
        XCTAssertEqual(got.sent.map(\.count), [200])
        got = await change(listed(now, own: nil, off: Array(old.prefix(180)) + Array(now.prefix(19)))) { try $1.off("m19", on: false, of: $0) }
        XCTAssertEqual(got.sent.map(\.count), [200])
        got = await change(listed(now, own: nil, off: old + Array(now.prefix(10)))) { try $1.off("m19", on: false, of: $0) }
        XCTAssertEqual(got.said, [.tooMany])
    }

    /// The window opened again while a change is on its way: the list is read after it, and a read asked before a
    /// change answers too late to be shown.
    func testAReadWaitsForTheChangeOnItsWay() async {
        let holder = RoomModelsHolder(), write = Held<Void>(), read = Held<RoomModels>()
        await holder.load("") { self.list(["opus"]) }.value
        holder.set(on: "", agent: "claude-code", profile: "p", off: { _, _ in ["opus"] }, write: { _ in try await write.call() }, read: { self.list(["opus"], off: ["opus"]) })
        await until(write.open == 1)
        holder.clear()
        XCTAssertNil(holder.list)
        let again = holder.load("", read: read.call)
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
        await holder.load("") { self.list(["opus"]) }.value
        let first = holder.load("", read: early.call)
        await until(early.open == 1)
        holder.set(on: "", agent: "claude-code", profile: "p", off: { _, _ in ["opus"] }, write: { _ in }, read: { self.list(["opus"], off: ["opus"]) })
        await until(self.profile(holder)?.off == ["opus"])
        early.answer(.success(list(["opus"])))
        await first.value
        XCTAssertEqual(profile(holder)?.off, ["opus"])
    }
}
