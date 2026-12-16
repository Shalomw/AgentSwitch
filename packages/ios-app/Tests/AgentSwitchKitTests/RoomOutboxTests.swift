import XCTest
@testable import AgentSwitchKit

/// What the user sent and the Mac has not said back yet (batch2-send.md, batch2-ios.md; Android's reviews #2687–#2690,
/// #2733, #2772).
@MainActor
final class RoomOutboxTests: XCTestCase {
    /// The Mac's answer to a message: with the number it was sent with (`keeps`: a Mac that keeps numbers), or none.
    private nonisolated static func said(_ outgoing: RoomOutgoing, seq: Int, keeps: Bool = true) -> RoomSaid {
        var message: [String: Any] = ["seq": seq, "from": "you", "to": [], "text": outgoing.text, "at": 1]
        if keeps { message["cid"] = outgoing.cid }
        if let topic = outgoing.topic { message["topic"] = topic }
        let data = try! JSONSerialization.data(withJSONObject: ["message": message, "receipts": [:]])
        return try! JSONDecoder().decode(RoomSaid.self, from: data)
    }

    private static func message(_ seq: Int, from: String = "you", cid: String?) -> RoomMessage {
        RoomMessage(seq: seq, from: from, text: "m\(seq)", cid: cid)
    }

    /// A Mac that answers each send as told, in turn; past the script, it takes it (keeping numbers). `hold`: the send
    /// waits until let go.
    @MainActor private final class Mac {
        enum Step { case take(keeps: Bool), fail(Error), hold }
        var script: [Step] = []
        private(set) var sent: [RoomOutgoing] = []
        private var held: [CheckedContinuation<Void, Never>] = []
        private var seq = 10

        func send(_ outgoing: RoomOutgoing) async throws -> RoomSaid {
            sent.append(outgoing)
            let step = script.isEmpty ? .take(keeps: true) : script.removeFirst()
            switch step {
            case .take(let keeps):
                seq += 1
                return RoomOutboxTests.said(outgoing, seq: seq, keeps: keeps)
            case .fail(let error):
                throw error
            case .hold:
                await withCheckedContinuation { held.append($0) }
                try Task.checkCancellation()
                seq += 1
                return RoomOutboxTests.said(outgoing, seq: seq)
            }
        }

        func letGo() { for h in held { h.resume() }; held = [] }
    }

    /// A pace that never comes by itself: only the connection back (`connected`) sends again.
    private static let never: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }

    private func outbox(_ mac: Mac, sleep: @escaping @Sendable (Duration) async throws -> Void = RoomOutboxTests.never,
                        said: @escaping @MainActor (RoomOutgoing, RoomMessage) -> Void = { _, _ in },
                        gone: @escaping @MainActor (RoomOutgoing) -> Void = { _ in }) -> RoomOutbox {
        RoomOutbox(send: { try await mac.send($0) }, said: said, gone: gone, random: { 0.5 }, sleep: sleep)
    }

    /// Waits for `condition`, a while at most.
    private func until(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), what)
    }

    /// Lets what is under way go as far as it goes.
    private func settle() async { for _ in 0..<20 { await Task.yield() }; try? await Task.sleep(for: .milliseconds(30)) }

    private let timeout = APIError.transport("The request timed out.")

    // MARK: - batch2-send.md

    func testTheNumberGoesAsIdempotencyKeyAndTheSameAgain() async throws {
        let transport = FakeTransport { req, _ in
            let body = #"{"message":{"seq":3,"from":"you","to":[],"text":"hi","at":1,"cid":"\#(req.value(forHTTPHeaderField: "Idempotency-Key") ?? "")"},"receipts":{}}"#
            return (Data(body.utf8), httpResponse(req.url))
        }
        let api = AgentSwitchAPI(endpoints: RotatingEndpoints([APIEndpoint(host: "192.168.1.5", port: 4713, kind: .lan)]), transport: transport, token: "t")
        let cid = RoomOutgoing.newCid()
        XCTAssertEqual(cid.count, 32)
        XCTAssertTrue(cid.allSatisfy(\.isHexDigit))
        let said = try await api.say("hi", in: "r1", cid: cid)
        _ = try await api.say("hi", in: "r1", cid: cid)
        XCTAssertEqual(said.message.cid, cid)
        XCTAssertEqual(transport.requests.map { $0.value(forHTTPHeaderField: "Idempotency-Key") }, [cid, cid])
        _ = try await api.say("no number", in: "r1")
        XCTAssertNil(transport.requests[2].value(forHTTPHeaderField: "Idempotency-Key"))
    }

    func testOnAMacThatKeepsNumbersALostAnswerStaysSendingAndGoesOnceWhenBack() async {
        let mac = Mac()
        var shown: [Int] = []
        let box = outbox(mac, said: { _, m in shown.append(m.seq) })
        box.submit(RoomOutgoing(room: "r1", text: "first"))
        await until("taken") { box.items.isEmpty }
        XCTAssertEqual(box.dedupes, true)
        mac.script = [.fail(timeout)]
        let second = RoomOutgoing(room: "r1", text: "second")
        box.submit(second)
        await until("tried") { mac.sent.count == 2 }
        await settle()
        XCTAssertEqual(box.items.map(\.state), [.sending], "kept Sending: the Mac keeps numbers")
        box.connected()
        await until("sent again") { box.items.isEmpty }
        await settle()
        XCTAssertEqual(mac.sent.map(\.cid), [mac.sent[0].cid, second.cid, second.cid], "once more, with its number")
        XCTAssertEqual(shown.count, 2)
    }

    func testOnAMacNotKnownToKeepNumbersALostAnswerIsNotSent() async {
        let mac = Mac()
        mac.script = [.take(keeps: false), .fail(timeout)]
        let box = outbox(mac)
        box.submit(RoomOutgoing(room: "r1", text: "first"))
        await until("taken") { box.items.isEmpty }
        XCTAssertEqual(box.dedupes, false, "the answer came with no number")
        box.submit(RoomOutgoing(room: "r1", text: "second"))
        await until("not sent") { box.items.first?.state == .notSent }
        XCTAssertNil(box.items.first?.why, "the way failed: no reason of the Mac's")
        box.connected()
        await settle()
        XCTAssertEqual(mac.sent.count, 2, "not sent again by itself")

        // Not known yet either (no answer so far): Not Sent too.
        let fresh = Mac()
        fresh.script = [.fail(timeout)]
        let first = outbox(fresh)
        first.submit(RoomOutgoing(room: "r1", text: "x"))
        await until("not sent") { first.items.first?.state == .notSent }
    }

    func testAnErrorOfTheMacsIsNotSentWithWhy() async {
        let mac = Mac()
        mac.script = [.fail(APIError.http(status: 400, message: "文件不存在")), .fail(RoomOutbox.Refused("文件超过 25 MB，没有发出。"))]
        let box = outbox(mac)
        box.submit(RoomOutgoing(room: "r1", text: "a"))
        box.submit(RoomOutgoing(room: "r1", text: "b"))
        await until("both not sent") { box.items.allSatisfy { $0.state == .notSent } && box.items.count == 2 }
        XCTAssertEqual(box.items.map(\.why), ["文件不存在", "文件超过 25 MB，没有发出。"])
    }

    func testAReadThatHoldsItsNumberAmongTheUsersOwnTakesItOff() async {
        let mac = Mac()
        mac.script = [.fail(APIError.offline)]
        var let_go: [String] = []
        let box = outbox(mac, gone: { let_go.append($0.cid) })
        let it = RoomOutgoing(room: "r1", text: "a")
        box.submit(it)
        await until("waiting") { mac.sent.count == 1 }
        await settle()
        // A member's message with the same number is not it (#2688); another room's neither.
        box.seen("r1", [Self.message(5, from: "luna", cid: it.cid)])
        box.seen("r2", [Self.message(5, cid: it.cid)])
        XCTAssertEqual(box.items.count, 1)
        box.seen("r1", [Self.message(4, cid: nil), Self.message(5, cid: it.cid)])
        XCTAssertTrue(box.items.isEmpty, "shown once: as the room's message")
        XCTAssertEqual(let_go, [it.cid])
        box.connected()
        await settle()
        XCTAssertEqual(mac.sent.count, 1, "not sent again")
    }

    func testOneRoomsMessagesGoInTheOrderSentOneAtATime() async {
        let mac = Mac()
        mac.script = [.hold]
        let box = outbox(mac)
        let a = RoomOutgoing(room: "r1", text: "a"), b = RoomOutgoing(room: "r1", text: "b", topic: 3), c = RoomOutgoing(room: "r1", text: "c")
        box.submit(a); box.submit(b); box.submit(c)
        await until("a on its way") { mac.sent.count == 1 }
        await settle()
        XCTAssertEqual(mac.sent.count, 1, "b and c wait for a — a topic's too: one line per room")
        mac.letGo()
        await until("all taken") { box.items.isEmpty }
        XCTAssertEqual(mac.sent.map(\.text), ["a", "b", "c"])
    }

    // MARK: - batch2-ios.md

    func testWhatNeverLeftThePhoneStaysSendingOnAnyMacAndGoesOnceWhenBack() async {
        for error in [APIError.offline, .unreachable, .unsent("Could not connect to the server.")] {
            let mac = Mac()
            mac.script = [.fail(error)]
            let box = outbox(mac)
            XCTAssertNil(box.dedupes, "nothing known of this Mac")
            box.submit(RoomOutgoing(room: "r1", text: "a"))
            await until("tried") { mac.sent.count == 1 }
            await settle()
            XCTAssertEqual(box.items.map(\.state), [.sending], "\(error): the Mac cannot have it")
            box.connected()
            await until("sent") { box.items.isEmpty }
            await settle()
            XCTAssertEqual(mac.sent.count, 2, "\(error): once")
        }
    }

    func testOneNotSentHoldsBackNoneAfterIt() async {
        let mac = Mac()
        mac.script = [.fail(APIError.http(status: 413, message: ""))]
        let box = outbox(mac)
        box.submit(RoomOutgoing(room: "r1", text: "picture"))
        box.submit(RoomOutgoing(room: "r1", text: "words"))
        await until("words taken") { box.items.count == 1 }
        XCTAssertEqual(box.items.first?.text, "picture")
        XCTAssertEqual(box.items.first?.state, .notSent)
        XCTAssertEqual(mac.sent.map(\.text), ["picture", "words"])
    }

    func testRetryGoesToTheEndWithItsNumber() async {
        let mac = Mac()
        mac.script = [.fail(APIError.http(status: 500, message: "busy")), .hold]
        let box = outbox(mac)
        let a = RoomOutgoing(room: "r1", text: "a")
        box.submit(a)
        await until("not sent") { box.items.first?.state == .notSent }
        box.submit(RoomOutgoing(room: "r1", text: "b"))
        await until("b on its way") { mac.sent.count == 2 }
        box.retry(a.cid)
        XCTAssertEqual(box.items.map(\.text), ["b", "a"], "after those waiting now")
        mac.letGo()
        await until("all taken") { box.items.isEmpty }
        XCTAssertEqual(mac.sent.map(\.text), ["a", "b", "a"])
        XCTAssertEqual(mac.sent[2].cid, a.cid)
    }

    func testSendingTakenOffIsNotSentWhenBack() async {
        let mac = Mac()
        mac.script = [.fail(APIError.offline)]
        let box = outbox(mac)
        let a = RoomOutgoing(room: "r1", text: "a")
        box.submit(a)
        box.submit(RoomOutgoing(room: "r1", text: "b"))
        await until("tried") { mac.sent.count == 1 }
        await settle()
        box.remove(a.cid)
        await until("b goes") { box.items.isEmpty }
        box.connected()
        await settle()
        XCTAssertEqual(mac.sent.map(\.text), ["a", "b"], "a not again")
    }

    func testAMessageTakenOffOnItsWayIsStoppedAndTheNextGoes() async {
        let mac = Mac()
        mac.script = [.hold]
        let box = outbox(mac)
        let a = RoomOutgoing(room: "r1", text: "a")
        box.submit(a)
        box.submit(RoomOutgoing(room: "r1", text: "b"))
        await until("a on its way") { mac.sent.count == 1 }
        box.remove(a.cid)
        await until("b taken without a's answer") { box.items.isEmpty }
        XCTAssertEqual(mac.sent.map(\.text), ["a", "b"])
        mac.letGo()
    }

    func testWithNoNumberInTheAnswerLaterLostAnswersAreNotSent() async {
        let mac = Mac()
        mac.script = [.take(keeps: true), .take(keeps: false), .fail(timeout)]
        let box = outbox(mac)
        box.submit(RoomOutgoing(room: "r1", text: "a"))
        box.submit(RoomOutgoing(room: "r1", text: "b"))
        await until("both taken") { box.items.isEmpty }
        XCTAssertEqual(box.dedupes, false, "the last answer says: an older Mac now")
        box.submit(RoomOutgoing(room: "r1", text: "c"))
        await until("not sent") { box.items.first?.state == .notSent }
    }

    func testWhileConnectedButFailingItGoesAgainAtThePace() async {
        let mac = Mac()
        mac.script = [.fail(APIError.unsent("refused")), .fail(APIError.unsent("refused"))]
        let paces = LockedBox<[Duration]>([])
        let box = outbox(mac, sleep: { pace in paces.withLock { $0.append(pace) } })
        box.submit(RoomOutgoing(room: "r1", text: "a"))
        await until("taken at last") { box.items.isEmpty }
        XCTAssertEqual(mac.sent.count, 3)
        XCTAssertEqual(paces.value, [.seconds(1), .seconds(1)], "1, 1, 2, 4, then 8 s (×0.8–1.2)")
    }

    /// Lead #3042, #3073: the wait of its own (no `sleep` handed in), gone through and ended while it sleeps. Built by
    /// Xcode 26.6 and run on macOS 26, awaiting a default closure written in the init's signature aborted the process.
    func testItsOwnWaitGoesAndIsEndedWhileItSleeps() async {
        let mac = Mac()
        mac.script = [.fail(APIError.unsent("refused")), .fail(APIError.unsent("refused"))]
        let quick = RoomOutbox(send: { try await mac.send($0) }, retry: RetrySchedule(steps: [.zero, .milliseconds(10)], jitter: 0), random: { 0.5 })
        quick.submit(RoomOutgoing(room: "r1", text: "a"))
        await until("sent after its own waits") { quick.items.isEmpty }
        XCTAssertEqual(mac.sent.count, 3)

        let slow = Mac()
        slow.script = [.fail(APIError.unsent("refused"))]
        let waiting = RoomOutbox(send: { try await slow.send($0) }, retry: RetrySchedule(steps: [.zero, .seconds(60)], jitter: 0), random: { 0.5 })
        waiting.submit(RoomOutgoing(room: "r1", text: "b"))
        await until("tried") { slow.sent.count == 1 }
        await settle()
        // The connection back while it sleeps: the sleep is stopped, and it goes.
        waiting.connected()
        await until("sent when the connection came back") { waiting.items.isEmpty }
        XCTAssertEqual(slow.sent.count, 2)
    }

    func testBehindNothingGoesAgainOnATimer() async {
        let mac = Mac()
        mac.script = [.fail(APIError.unsent("refused"))]
        let box = outbox(mac, sleep: { _ in })
        box.leave()
        box.submit(RoomOutgoing(room: "r1", text: "a"))
        await until("tried") { mac.sent.count == 1 }
        await settle()
        XCTAssertEqual(mac.sent.count, 1, "its time came behind: it waits")
        box.front()
        await settle()
        XCTAssertEqual(mac.sent.count, 1, "in front, it waits for the connection checked")
        box.connected()
        await until("sent") { box.items.isEmpty }
    }

    func testRoomsHaveLinesOfTheirOwnAndOnlyTheConnectionWakesThemAll() async {
        let mac = Mac()
        mac.script = [.fail(APIError.offline), .fail(APIError.offline)]
        let box = outbox(mac)
        let a = RoomOutgoing(room: "r1", text: "a"), b = RoomOutgoing(room: "r2", text: "b"), a2 = RoomOutgoing(room: "r1", text: "a2")
        box.submit(a); box.submit(b); box.submit(a2)
        await until("both rooms tried") { mac.sent.count == 2 }
        await settle()
        // Taking a2 off (not the one waiting) wakes nothing (#2772).
        box.remove(a2.cid)
        await settle()
        XCTAssertEqual(mac.sent.count, 2)
        box.connected()
        await until("both sent") { box.items.isEmpty }
        XCTAssertEqual(Set(mac.sent.suffix(2).map(\.text)), ["a", "b"])
    }

    func testASendToTheMacBeforeThatEndsAfterIsNothingToThisOne() async {
        let mac = Mac()
        mac.script = [.hold]
        var shown: [String] = []
        let box = outbox(mac, said: { o, _ in shown.append(o.text) })
        box.submit(RoomOutgoing(room: "r1", text: "old"))
        await until("on its way") { mac.sent.count == 1 }
        box.reset()
        XCTAssertTrue(box.items.isEmpty)
        mac.letGo()
        await settle()
        XCTAssertTrue(shown.isEmpty, "nothing said of it here")
        XCTAssertNil(box.dedupes, "nothing known of the next Mac")
        box.submit(RoomOutgoing(room: "r1", text: "new"))
        await until("the new one taken") { box.items.isEmpty }
        XCTAssertEqual(shown, ["new"])
    }

    /// The last Mac's answer already in, the line not yet on to it, when the Mac changes: what it says (whether that
    /// Mac keeps numbers) is nothing to the next. The change comes after 0…24 turns, so some fall in that moment.
    func testAnAnswerInJustBeforeAnotherMacIsNothingToIt() async {
        for turns in 0...24 {
            let mac = Mac()
            mac.script = [.hold]
            var shown: [String] = []
            let box = outbox(mac, said: { o, _ in shown.append(o.text) })
            box.submit(RoomOutgoing(room: "r1", text: "old"))
            await until("on its way") { mac.sent.count == 1 }
            mac.letGo()
            for _ in 0..<turns { await Task.yield() }
            box.reset()
            await settle()
            XCTAssertNil(box.dedupes, "\(turns) turns: nothing known of the next Mac")
            XCTAssertTrue(shown.isEmpty || shown == ["old"], "\(turns) turns")
        }
    }

    func testNothingSendingTellsTheTimeBehindCanBeLetGo() async {
        let mac = Mac()
        mac.script = [.hold]
        let box = outbox(mac)
        var settled = 0
        box.settled = { settled += 1 }
        box.submit(RoomOutgoing(room: "r1", text: "a"))
        await until("on its way") { mac.sent.count == 1 }
        XCTAssertEqual(settled, 0)
        mac.letGo()
        await until("taken") { box.items.isEmpty }
        XCTAssertGreaterThan(settled, 0)
    }

    /// Review #3024: the only one Not Sent, tapped: it is Sending again at once, with no moment between where nothing
    /// is, so the time behind the app just asked for is kept while it goes.
    func testRetryOfTheOnlyOneNeverLooksSettled() async {
        let mac = Mac()
        mac.script = [.fail(APIError.http(status: 503, message: "busy")), .hold]
        let box = outbox(mac)
        var settled = 0
        box.settled = { settled += 1 }
        box.submit(RoomOutgoing(room: "r1", text: "a"))
        await until("not sent") { box.items.first?.state == .notSent }
        settled = 0
        box.retry(box.items[0].cid)
        await until("sent again") { mac.sent.count == 2 }
        XCTAssertEqual(settled, 0)
        XCTAssertEqual(box.items.map(\.state), [.sending])
        mac.letGo()
        await until("taken") { box.items.isEmpty }
        XCTAssertGreaterThan(settled, 0)
    }

    // MARK: - review #2980, #2981, #2984

    /// Review #2980: A lost on a Mac that keeps numbers waits; another room's answer then comes with none. Back, A is
    /// Not Sent (it may be there) and C after it goes; only a tap sends A again.
    func testWhatMayBeThereIsAskedAgainBeforeItGoesAgain() async {
        let mac = Mac()
        let box = outbox(mac)
        box.submit(RoomOutgoing(room: "r1", text: "seed"))
        await until("seed taken") { box.items.isEmpty }
        XCTAssertEqual(box.dedupes, true)
        mac.script = [.fail(timeout)]
        let a = RoomOutgoing(room: "r1", text: "a"), c = RoomOutgoing(room: "r1", text: "c")
        box.submit(a)
        box.submit(c)
        await until("a tried") { mac.sent.count == 2 }
        await settle()
        XCTAssertEqual(box.items.map(\.state), [.sending, .sending], "kept: the Mac kept numbers then")
        XCTAssertEqual(box.items.first?.mayBeThere, true)
        mac.script = [.take(keeps: false), .take(keeps: false)]
        box.submit(RoomOutgoing(room: "r2", text: "b"))
        await until("b taken") { mac.sent.count == 3 && !box.items.contains { $0.room == "r2" } }
        XCTAssertEqual(box.dedupes, false, "this Mac keeps none now")
        box.connected()
        await until("c sent") { !box.holds(c.cid) }
        await settle()
        XCTAssertEqual(mac.sent.map(\.text), ["seed", "a", "b", "c"], "a not sent again by itself")
        XCTAssertEqual(box.items.map(\.cid), [a.cid])
        XCTAssertEqual(box.items.first?.state, .notSent)
        XCTAssertNil(box.items.first?.why, "the way failed: no reason of the Mac's")
        XCTAssertEqual(box.dedupes, false)
        // The user's choice: sent again on this Mac too.
        box.retry(a.cid)
        await until("a sent on the tap") { box.items.isEmpty }
        XCTAssertEqual(mac.sent.map(\.text), ["seed", "a", "b", "c", "a"])
    }

    /// Review #2980: once it may be there, a later try that never left the phone does not make it safe to send again.
    func testMayBeThereOutlivesATryThatNeverLeft() async {
        let mac = Mac()
        let box = outbox(mac)
        box.submit(RoomOutgoing(room: "r1", text: "seed"))
        await until("seed taken") { box.items.isEmpty }
        mac.script = [.fail(timeout), .fail(APIError.offline)]
        let a = RoomOutgoing(room: "r1", text: "a")
        box.submit(a)
        await until("a tried") { mac.sent.count == 2 }
        await settle()
        box.connected()
        await until("a tried again") { mac.sent.count == 3 }
        await settle()
        XCTAssertEqual(box.items.first?.state, .sending, "never left this time, on a Mac that keeps numbers: kept")
        XCTAssertEqual(box.items.first?.mayBeThere, true, "still: the first try may be there")
        mac.script = [.take(keeps: false)]
        box.submit(RoomOutgoing(room: "r2", text: "b"))
        await until("b taken") { mac.sent.count == 4 && !box.items.contains { $0.room == "r2" } }
        box.connected()
        await until("not sent") { box.items.first?.state == .notSent }
        await settle()
        XCTAssertEqual(mac.sent.map(\.text), ["seed", "a", "a", "b"])
    }

    /// What never left the phone at all is sent again by itself on any Mac, as before.
    func testWhatNeverLeftGoesAgainOnAMacThatKeepsNone() async {
        let mac = Mac()
        mac.script = [.take(keeps: false), .fail(APIError.offline)]
        let box = outbox(mac)
        box.submit(RoomOutgoing(room: "r1", text: "seed"))
        await until("seed taken") { box.items.isEmpty }
        XCTAssertEqual(box.dedupes, false)
        box.submit(RoomOutgoing(room: "r1", text: "a"))
        await until("a tried") { mac.sent.count == 2 }
        await settle()
        XCTAssertEqual(box.items.first?.mayBeThere, false)
        box.connected()
        await until("a sent") { box.items.isEmpty }
        XCTAssertEqual(mac.sent.map(\.text), ["seed", "a", "a"])
    }

    /// Review #2981: a timer set in front, the app behind and in front again before it is due: it ends no wait — only
    /// the connection checked in front (`connected`) does.
    func testATimerSetBeforeTheAppWentBehindSendsNothing() async {
        let mac = Mac()
        mac.script = [.fail(APIError.unsent("refused"))]
        let box = outbox(mac, sleep: { _ in try await Task.sleep(for: .milliseconds(150)) })
        box.submit(RoomOutgoing(room: "r1", text: "a"))
        await until("tried") { mac.sent.count == 1 }
        try? await Task.sleep(for: .milliseconds(30))
        box.leave()
        box.front()
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(mac.sent.count, 1, "its timer was set before the app went behind")
        box.connected()
        await until("sent") { box.items.isEmpty }
        XCTAssertEqual(mac.sent.count, 2)

        // A wait begun behind has no timer: in front again, it waits for the check too.
        let late = Mac()
        late.script = [.fail(APIError.unsent("refused"))]
        let behind = outbox(late, sleep: { _ in try await Task.sleep(for: .milliseconds(50)) })
        behind.leave()
        behind.submit(RoomOutgoing(room: "r1", text: "b"))
        await until("tried") { late.sent.count == 1 }
        behind.front()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(late.sent.count, 1)
        behind.connected()
        await until("sent") { behind.items.isEmpty }
    }

    /// Review #2984: a read that holds it shows its message before the waiting row goes — said, as an answer would be —
    /// so the topic it was sent to as well shows it while the topic's own read has not.
    func testAReadThatHoldsItSaysItsMessage() async {
        let mac = Mac()
        mac.script = [.hold]
        var shown: [(String, Int, String?)] = []
        let box = outbox(mac, said: { outgoing, m in shown.append((outgoing.cid, m.seq, m.cid)) })
        let a = RoomOutgoing(room: "r1", text: "a", topic: 5, alsoRoom: true)
        box.submit(a)
        await until("on its way") { mac.sent.count == 1 }
        let read = RoomMessage(seq: 18, from: "you", text: "a", topic: 5, alsoRoom: true, cid: a.cid)
        box.seen("r1", [Self.message(17, cid: nil), read])
        XCTAssertTrue(box.items.isEmpty)
        XCTAssertEqual(shown.map(\.0), [a.cid])
        XCTAssertEqual(shown.first?.1, 18, "the message as the read has it")
        mac.letGo()
        await settle()
        XCTAssertEqual(shown.count, 1, "its answer, after, says nothing more")
    }

    /// Before a byte of the request went (batch2-ios.md §1) or maybe after: told apart by URL loading's own code.
    func testWhatNeverLeftThePhoneIsToldApart() {
        for code in [URLError.Code.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet, .secureConnectionFailed,
                     .serverCertificateUntrusted] {
            let error = APIError.of(URLError(code))
            XCTAssertTrue(error.neverLeft, "\(code)")
            XCTAssertTrue(error.isNetworkFailure && error.isTransport, "\(code): a network failure still")
        }
        for code in [URLError.Code.timedOut, .networkConnectionLost, .badServerResponse, .cannotParseResponse] {
            let error = APIError.of(URLError(code))
            XCTAssertFalse(error.neverLeft, "\(code): may have reached the Mac")
            XCTAssertEqual(error, .transport(URLError(code).localizedDescription))
        }
        XCTAssertTrue(APIError.offline.neverLeft && APIError.unreachable.neverLeft && APIError.pinMismatch(seen: nil).neverLeft)
        XCTAssertFalse(APIError.http(status: 500, message: "").neverLeft)
    }

    // MARK: - #2689: the same Wi-Fi back

    /// Wi-Fi, none, a message sent then (no network: kept), the same Wi-Fi back: the address kept comes back, and what
    /// waits goes, once.
    func testTheSameWiFiBackWakesWhatWaits() async {
        let wifi = APIEndpoint(host: "192.168.1.5", port: 4713, kind: .lan)
        var wakes = OutboxWakes()
        XCTAssertTrue(wakes.connection(wifi), "connected")
        XCTAssertFalse(wakes.connection(wifi), "the same: nothing new")
        let mac = Mac()
        mac.script = [.fail(APIError.offline)]
        let box = outbox(mac)
        XCTAssertFalse(wakes.connection(nil), "Waiting for Network")
        box.submit(RoomOutgoing(room: "r1", text: "a"))
        await until("tried") { mac.sent.count == 1 }
        await settle()
        if wakes.connection(wifi) { box.connected() } else { XCTFail("the address kept, back: what waits goes") }
        await until("sent") { box.items.isEmpty }
        await settle()
        XCTAssertEqual(mac.sent.count, 2, "once")
        let other = APIEndpoint(host: "100.101.102.103", port: 4713, kind: .tailnet)
        XCTAssertTrue(wakes.connection(other), "another address")
        wakes.reset()
        XCTAssertTrue(wakes.connection(other), "another Mac: as new")
    }
}
