import AgentSwitchLive
import XCTest
@testable import AgentSwitchKit

/// The phone telling its Macs how to push to it (push-v2-plan.md §2.5, §2.7): the two steps' requests, the Mac's
/// answers, the relay's addresses. Made-up keys, tokens and relays only.
final class PushRegisterTests: XCTestCase {
    private let lan = APIEndpoint(host: "192.168.1.5", port: 4713, kind: .lan)
    private let key = Data((0..<32).map { UInt8($0) })
    private let permit = PushPermit(phone: "1QUJDRA", secret: Data(repeating: 5, count: 32))

    private func text(_ body: PushRegister.Body) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(body), as: UTF8.self)
    }

    func testTheFirstStepSaysTheKeyTheLookAndTheAlerts() throws {
        let look = PushRegister.Look(classic: true, pictures: ["a1b2c3d4e5f6"])
        XCTAssertEqual(try text(PushRegister.first(key: key, look: look, alerts: .init(), current: true)),
                       #"{"alerts":{"mentions":true,"needsYou":true},"key":{"id":"630dcd29","secret":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="},"look":{"classic":true,"pictures":["a1b2c3d4e5f6"]}}"#)
        // Not the current Mac: the card's handles cleared there.
        let other = try text(PushRegister.first(key: key, look: look, alerts: .init(needsYou: true, mentions: false), current: false))
        XCTAssertTrue(other.contains(#""activity":null"#) && other.contains(#""start":null"#))
        XCTAssertTrue(other.contains(#""mentions":false"#))
        // The card turned off on the phone: cleared on the current Mac too, in the first step (review #1619) — and the
        // second gives the alert's handle alone.
        let off = try text(PushRegister.first(key: key, look: look, alerts: .init(), current: true, card: false))
        XCTAssertTrue(off.contains(#""activity":null"#) && off.contains(#""start":null"#))
        // The silent sound said only where the Mac said `quiet` (lead #2160): left out otherwise, for a Mac before takes
        // the alerts strictly.
        XCTAssertFalse(try text(PushRegister.first(key: key, look: look, alerts: .init(), current: true)).contains("quiet"))
        XCTAssertTrue(try text(PushRegister.first(key: key, look: look, alerts: .init(quiet: true), current: true))
            .contains(#""alerts":{"mentions":true,"needsYou":true,"quiet":true}"#))
        let quiet = { (json: String) in try JSONDecoder().decode(PushRegister.Answer.self, from: Data(json.utf8)).quiet }
        XCTAssertTrue(try quiet(#"{"mode":"relay","relay":"https://r.example","pushing":true,"card":null,"quiet":true}"#))
        XCTAssertFalse(try quiet(#"{"mode":"relay","relay":"https://r.example","pushing":true,"card":null}"#))
        // The Mac pushes the user's own ends itself (lead #2267); a Mac before does not say so.
        let results = { (json: String) in try JSONDecoder().decode(PushRegister.Answer.self, from: Data(json.utf8)).results }
        XCTAssertTrue(try results(#"{"mode":"relay","relay":"https://r.example","pushing":true,"card":null,"results":true}"#))
        XCTAssertFalse(try results(#"{"mode":"relay","relay":"https://r.example","pushing":true,"card":null,"quiet":true}"#))
        // No start token given (lead #2145): its handle cleared in the first step already, the card's left to the second
        // (review #2149: a telling that stops after the first leaves no start handle on the Mac).
        let noStart = try text(PushRegister.first(key: key, look: look, alerts: .init(), current: true, start: false))
        XCTAssertTrue(noStart.contains(#""start":null"#) && !noStart.contains(#""activity""#))
        let permit = PushPermit(phone: "p1", secret: Data(repeating: 9, count: 32))
        let second = try PushRegister.second(relay: "https://relay.example", permit: permit,
                                             tokens: .init(device: "aa", start: "bb", activity: (id: "act", token: "cc")), env: "production",
                                             current: true, card: false, now: Date(timeIntervalSince1970: 1_000_000))
        XCTAssertEqual(second.start, .clear)
        XCTAssertEqual(second.activity, .clear)
        guard case .set = second.alert else { return XCTFail("no alert handle") }
    }

    func testTheSecondStepGivesHandlesForTheRelay() throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let tokens = PushRegister.Tokens(device: "aa01", start: "bb02", activity: (id: "A-1", token: "cc03"))
        let body = try PushRegister.second(relay: "https://relay.example", permit: permit, tokens: tokens, env: "sandbox", current: true, now: now)
        guard case .set(let alert) = body.alert, case .set(let start) = body.start, case .set(let activity) = body.activity else {
            return XCTFail("three handles")
        }
        XCTAssertEqual(body.relay, .set("https://relay.example"))
        XCTAssertEqual(activity.id, "A-1")
        for (handle, kind, token) in [(alert, "alert", "aa01"), (start, "start", "bb02"), (activity.handle, "activity", "cc03")] {
            let opened = try PushHandle.open(handle, secret: permit.secret)
            XCTAssertEqual(opened.phone, permit.phone)
            XCTAssertEqual(String(decoding: opened.json, as: UTF8.self),
                           #"{"kind":"\#(kind)","token":"\#(token)","env":"sandbox","until":\#(1_765_000_000 + 30 * 86_400)}"#)
        }
        // Another Mac: the alerts only. No device token yet: cleared.
        let other = try PushRegister.second(relay: "https://relay.example", permit: permit, tokens: PushRegister.Tokens(start: "bb02"), env: "sandbox", current: false)
        XCTAssertEqual(other.alert, .clear)
        XCTAssertEqual(other.start, .clear)
        XCTAssertEqual(other.activity, .clear)
        XCTAssertFalse(try text(other).contains("bb02"))
    }

    func testTheMacAnswersInThreeWays() async throws {
        let replies: [(Int, String)] = [(200, #"{"mode":"relay","relay":"https://relay.example","pushing":true}"#),
                                        (409, #"{"relay":"https://other.example"}"#), (404, #"{"error":"not found"}"#),
                                        (200, #"{"mode":"phone","relay":null,"pushing":false}"#)]
        let transport = FakeTransport { req, n in (Data(replies[n].1.utf8), httpResponse(req.url, status: replies[n].0)) }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        let body = PushRegister.first(key: key, look: .init(classic: false, pictures: []), alerts: .init(), current: true)
        let first = try await api.pushRegister(body)
        XCTAssertEqual(first, .answered(.init(mode: "relay", relay: "https://relay.example", pushing: true)))
        if case .answered(let answer) = first { XCTAssertEqual(answer.throughRelay, "https://relay.example") }
        let second = try await api.pushRegister(body)
        XCTAssertEqual(second, .otherRelay("https://other.example"))
        let third = try await api.pushRegister(body)
        XCTAssertEqual(third, .unsupported)
        let fourth = try await api.pushRegister(body)
        if case .answered(let answer) = fourth { XCTAssertNil(answer.throughRelay) } else { XCTFail() }
        XCTAssertEqual(transport.requests.first?.httpMethod, "POST")
        XCTAssertEqual(transport.paths.first, "/push/register")
    }

    func testARelayIsHTTPSOrThisMachine() {
        XCTAssertNotNil(PushRelay.url("https://relay.example"))
        XCTAssertNotNil(PushRelay.url("http://127.0.0.1:8787"))
        XCTAssertNotNil(PushRelay.url("http://localhost:8787"))
        XCTAssertNil(PushRelay.url("http://relay.example"))
        XCTAssertNil(PushRelay.url("https://user@relay.example"))
        XCTAssertNil(PushRelay.url("ftp://relay.example"))
        XCTAssertNil(PushRelay.url("relay.example"))
    }

    /// The two steps against a Mac whose relay changed between them: the handles made again for its new relay, with
    /// that relay's permit; a Mac with no relay, one step; a Mac from before pushes, nil.
    func testOneMacToldInTwoSteps() async throws {
        let replies: [(Int, String)] = [(200, #"{"mode":"relay","relay":"https://relay.example","pushing":false}"#),
                                        (409, #"{"relay":"https://other.example"}"#),
                                        (200, #"{"mode":"relay","relay":"https://other.example","pushing":true}"#),
                                        (200, #"{"mode":"phone","relay":null,"pushing":false}"#),
                                        (404, #"{"error":"not found"}"#)]
        let transport = FakeTransport { req, n in (Data(replies[n].1.utf8), httpResponse(req.url, status: replies[n].0)) }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        let tokens = PushRegister.Tokens(device: "aa01", start: "bb02", activity: (id: "A-1", token: "cc03"))
        let look = PushRegister.Look(classic: false, pictures: [])
        var asked: [String] = []
        let answer = try await PushRegister.tell(api, key: key, look: look, alerts: .init(), tokens: tokens, current: true, env: "sandbox") { relay, _, renew in
            XCTAssertFalse(renew)
            asked.append(relay)
            return self.permit
        }
        XCTAssertEqual(answer, .init(answer: .init(mode: "relay", relay: "https://other.example", pushing: true), confirmed: true))
        XCTAssertEqual(asked, ["https://relay.example", "https://other.example"])
        let sent = try transport.requests.map { try JSONSerialization.jsonObject(with: XCTUnwrap($0.httpBody)) as? [String: Any] ?? [:] }
        XCTAssertEqual(sent.count, 3)
        XCTAssertNotNil(sent[0]["key"])
        XCTAssertNil(sent[0]["relay"])
        XCTAssertEqual(sent[1]["relay"] as? String, "https://relay.example")
        XCTAssertEqual(sent[2]["relay"] as? String, "https://other.example")
        XCTAssertNil(sent[2]["key"])
        XCTAssertNotNil(sent[2]["alert"] as? String)

        let phone = try await PushRegister.tell(api, key: key, look: look, alerts: .init(), tokens: tokens, current: true, env: "sandbox") { _, _, _ in
            XCTFail("no relay, no permit"); return self.permit
        }
        XCTAssertEqual(phone.answer?.mode, "phone")
        XCTAssertTrue(phone.confirmed)
        let old = try await PushRegister.tell(api, key: key, look: look, alerts: .init(), tokens: tokens, current: false, env: "sandbox") { _, _, _ in self.permit }
        XCTAssertNil(old.answer)
        XCTAssertEqual(transport.requests.count, 5)
    }

    /// The Mac says the relay no longer takes the phone's handles (`newPermit`, lead #1648): the permit is asked for
    /// anew before the handles are made; a Mac before it says nothing of it.
    func testANewPermitWhenTheMacSaysSo() async throws {
        let replies: [(Int, String)] = [(200, #"{"mode":"relay","relay":"https://relay.example","pushing":true,"newPermit":true}"#),
                                        (200, #"{"mode":"relay","relay":"https://relay.example","pushing":true}"#)]
        let transport = FakeTransport { req, n in (Data(replies[n].1.utf8), httpResponse(req.url, status: replies[n].0)) }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        var renewed: [Bool] = []
        let answer = try await PushRegister.tell(api, key: key, look: .init(classic: true, pictures: []), alerts: .init(),
                                                 tokens: .init(device: "aa01"), current: true, env: "sandbox") { _, _, renew in
            renewed.append(renew)
            return self.permit
        }
        XCTAssertEqual(renewed, [true])
        XCTAssertEqual(answer, .init(answer: .init(mode: "relay", relay: "https://relay.example", pushing: true), confirmed: true))
        XCTAssertEqual(try JSONDecoder().decode(PushRegister.Answer.self, from: Data(#"{"mode":"phone","relay":null,"pushing":false}"#.utf8)).newPermit, false)
    }

    /// A relay with its own certificate (lead #1720): its pin said with the relay, in the answer and with a 409, given
    /// where the permit is had; none from a relay with a domain's certificate or a Mac before; not one: none.
    func testTheRelaysPinGoesWithIt() async throws {
        let a = String(repeating: "ab", count: 32), b = String(repeating: "CD", count: 32)
        let replies: [(Int, String)] = [(200, #"{"mode":"relay","relay":"https://one.example","pushing":false,"relayPin":"\#(a)"}"#),
                                        (409, #"{"relay":"https://two.example","relayPin":"\#(b)"}"#),
                                        (200, #"{"mode":"relay","relay":"https://two.example","pushing":true}"#)]
        let transport = FakeTransport { req, n in (Data(replies[n].1.utf8), httpResponse(req.url, status: replies[n].0)) }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        var asked: [String] = []
        let reply = try await PushRegister.tell(api, key: key, look: .init(classic: true, pictures: []), alerts: .init(),
                                                tokens: .init(device: "aa01"), current: true, env: "sandbox") { relay, trust, _ in
            asked.append("\(relay) \(trust.pin ?? "-")")
            return self.permit
        }
        XCTAssertTrue(reply.confirmed)
        XCTAssertEqual(asked, ["https://one.example \(a)", "https://two.example \(b.lowercased())"])
        let decode = { (json: String) in try JSONDecoder().decode(PushRegister.Answer.self, from: Data(json.utf8)).relayTrust }
        XCTAssertEqual(try decode(#"{"mode":"relay","relay":"https://r.example","pushing":true}"#), .unsaid)
        XCTAssertEqual(try decode(#"{"mode":"relay","relay":"https://r.example","pushing":true,"relayPin":null}"#), .system)
        XCTAssertEqual(try decode(#"{"mode":"relay","relay":"https://r.example","pushing":true,"relayPin":"xyz"}"#), .system)
        // The card the Mac keeps (lead #2017): its id, none, or a Mac before that does not say.
        let card = { (json: String) in try JSONDecoder().decode(PushRegister.Answer.self, from: Data(json.utf8)).card }
        XCTAssertEqual(try card(#"{"mode":"relay","relay":"https://r.example","pushing":false,"card":"A1B2"}"#), "A1B2")
        XCTAssertNil(try card(#"{"mode":"relay","relay":"https://r.example","pushing":true,"card":null}"#))
        XCTAssertNil(try card(#"{"mode":"phone","relay":null,"pushing":false}"#))
        // Said at all, null or an id: a Mac before (1.5.17) says nothing of it (review #2149).
        let says = { (json: String) in try JSONDecoder().decode(PushRegister.Answer.self, from: Data(json.utf8)).saysCard }
        XCTAssertTrue(try says(#"{"mode":"relay","relay":"https://r.example","pushing":true,"card":null}"#))
        XCTAssertFalse(try says(#"{"mode":"relay","relay":"https://r.example","pushing":true}"#))
        // Not said: the one kept stays; said: that one, or none.
        XCTAssertEqual(PushRegister.RelayTrust.unsaid.pin(kept: a), a)
        XCTAssertNil(PushRegister.RelayTrust.system.pin(kept: a))
        XCTAssertEqual(PushRegister.RelayTrust.pinned(b.lowercased()).pin(kept: a), b.lowercased())
        let kept = try JSONDecoder().decode(PushPermit.self, from: Data(#"{"phone":"p1","secret":"AAAA"}"#.utf8))
        XCTAssertNil(kept.pin)   // kept before pins: the system's trust
    }

    /// No token to make a handle for (review #1668): no permit asked for, new or kept; the handles cleared, the
    /// answer taken though the Mac still says `newPermit` — a new one waits for a token.
    func testNoPermitWhereNoHandleIsMade() async throws {
        let refused = (200, #"{"mode":"relay","relay":"https://relay.example","pushing":false,"newPermit":true}"#)
        let replies: [(Int, String)] = [refused, refused]
        let transport = FakeTransport { req, n in (Data(replies[n].1.utf8), httpResponse(req.url, status: replies[n].0)) }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        var asked = 0
        let reply = try await PushRegister.tell(api, key: key, look: .init(classic: true, pictures: []), alerts: .init(),
                                                tokens: .init(start: "bb02"), current: true, card: false, env: "sandbox") { _, _, _ in
            asked += 1
            return self.permit
        }
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertTrue(reply.confirmed)
        let sent = try XCTUnwrap(transport.requests.last?.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        XCTAssertTrue(body["alert"] is NSNull)
        XCTAssertTrue(body["start"] is NSNull)
        XCTAssertFalse(PushRegister.makes(.init(start: "bb02"), current: false))
        XCTAssertTrue(PushRegister.makes(.init(start: "bb02"), current: true))
    }

    /// Refused between the two steps (review #1653): the second step's answer says it, and the handles are made again
    /// once with a new permit — not more.
    func testANewPermitSaidAfterTheSecondStep() async throws {
        let replies: [(Int, String)] = [(200, #"{"mode":"relay","relay":"https://relay.example","pushing":true}"#),
                                        (200, #"{"mode":"relay","relay":"https://relay.example","pushing":true,"newPermit":true}"#),
                                        (200, #"{"mode":"relay","relay":"https://relay.example","pushing":true,"newPermit":true}"#)]
        let transport = FakeTransport { req, n in (Data(replies[n].1.utf8), httpResponse(req.url, status: replies[n].0)) }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        var renewed: [Bool] = []
        let answer = try await PushRegister.tell(api, key: key, look: .init(classic: true, pictures: []), alerts: .init(),
                                                 tokens: .init(device: "aa01"), current: true, env: "sandbox") { _, _, renew in
            renewed.append(renew)
            return self.permit
        }
        XCTAssertEqual(renewed, [false, true])
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertEqual(answer.answer?.newPermit, true)
        XCTAssertFalse(answer.confirmed, "still refused after a new permit: not counted on (review #1665)")
    }

    /// The handles not taken — a relay moved twice, a Mac that stopped knowing pushes between the steps — leave the
    /// first answer unconfirmed (review #1665).
    func testAnswerNotConfirmedWhereTheHandlesWereNotTaken() async throws {
        for second in [[(409, #"{"relay":"https://b.example"}"#), (409, #"{"relay":"https://c.example"}"#)], [(404, #"{"error":"not found"}"#)]] {
            let replies = [(200, #"{"mode":"relay","relay":"https://relay.example","pushing":true}"#)] + second
            let transport = FakeTransport { req, n in (Data(replies[n].1.utf8), httpResponse(req.url, status: replies[n].0)) }
            let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
            let reply = try await PushRegister.tell(api, key: key, look: .init(classic: true, pictures: []), alerts: .init(),
                                                    tokens: .init(device: "aa01"), current: true, env: "sandbox") { _, _, _ in self.permit }
            XCTAssertEqual(reply.answer?.pushing, true)
            XCTAssertFalse(reply.confirmed)
        }
    }

    /// Removed while it is told (review #1663): stopped after the first answer, before a permit is had or handles
    /// sent; the relay told of before its handles go.
    func testTellingStopsOnceTheMacIsGone() async throws {
        let relay = (200, #"{"mode":"relay","relay":"https://relay.example","pushing":true}"#)
        let replies: [(Int, String)] = [relay, relay, relay]
        let transport = FakeTransport { req, n in (Data(replies[n].1.utf8), httpResponse(req.url, status: replies[n].0)) }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        var paired = true, permits = 0
        do {
            _ = try await PushRegister.tell(api, key: key, look: .init(classic: true, pictures: []), alerts: .init(), tokens: .init(device: "aa01"),
                                            current: true, env: "sandbox", still: { let p = paired; paired = false; return p }) { _, _, _ in
                permits += 1
                return self.permit
            }
            XCTFail("not stopped")
        } catch is PushRegister.Stopped {}
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(permits, 0)
        var given: [String] = []
        let reply = try await PushRegister.tell(api, key: key, look: .init(classic: true, pictures: []), alerts: .init(), tokens: .init(device: "aa01"),
                                                current: true, env: "sandbox", giving: { given.append($0) }) { _, _, _ in self.permit }
        XCTAssertTrue(reply.confirmed)
        XCTAssertEqual(given, ["https://relay.example"])
    }

    /// A permit put aside for a removed Mac (review #1613): let go once the relay has it, or when it never will (a proof
    /// it does not know, an address that is not one); kept for later otherwise, but not past thirty days.
    func testARevocationPutAsideIsTriedUntilItHolds() {
        let since = Date(timeIntervalSince1970: 1_000_000)
        let soon = since.addingTimeInterval(3_600), late = since.addingTimeInterval(PushRevokeStore.keep)
        XCTAssertTrue(PushRevokeStore.done(after: nil, since: since, now: soon))
        XCTAssertTrue(PushRevokeStore.done(after: PushRelay.Failure.refused(400), since: since, now: soon))
        XCTAssertTrue(PushRevokeStore.done(after: PushRelay.Failure.address, since: since, now: soon))
        XCTAssertFalse(PushRevokeStore.done(after: PushRelay.Failure.refused(503), since: since, now: soon))
        XCTAssertFalse(PushRevokeStore.done(after: URLError(.notConnectedToInternet), since: since, now: soon))
        XCTAssertTrue(PushRevokeStore.done(after: URLError(.notConnectedToInternet), since: since, now: late))
        let pending = PushRevokeStore.Pending(relay: "https://relay.example", permit: PushPermit(phone: "p1", secret: Data(repeating: 7, count: 32)), since: since)
        XCTAssertEqual(try JSONDecoder().decode(PushRevokeStore.Pending.self, from: JSONEncoder().encode(pending)), pending)
    }
}
