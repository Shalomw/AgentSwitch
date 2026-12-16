import XCTest
@testable import AgentSwitchKit

/// Reads of one thing taken in the order they were sent (review #2639, #2655; as Android's #2590, #2593, #2622–#2624).
final class ReadsInOrderTests: XCTestCase {
    private let lan = APIEndpoint(host: "192.168.1.5", port: 4713, kind: .lan)
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("reads-in-order-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// One answer per request, in the order they go out: after `wait`, a status and words (and an ETag), or a failure.
    private struct Scripted: Sendable {
        var wait: Duration = .zero
        var status = 200
        var body = ""
        var etag: String?
        var fails = false
        var error: APIError?
    }

    private func api(_ script: [Scripted], coalesce: Bool = false) -> (AgentSwitchAPI, FakeTransport) {
        let transport = FakeTransport { req, n in
            let s = n < script.count ? script[n] : Scripted(body: "more")
            await uncancelledSleep(s.wait)
            if s.fails { throw APIError.transport("the network went") }
            if let error = s.error { throw error }
            var fields = ["Content-Type": "application/json"]
            if let etag = s.etag { fields["ETag"] = etag }
            return (Data(s.body.utf8), HTTPURLResponse(url: req.url!, statusCode: s.status, httpVersion: "HTTP/1.1", headerFields: fields)!)
        }
        var api = AgentSwitchAPI(endpoints: RotatingEndpoints([lan]), transport: transport, token: "t")
        api.cache = ResponseCache(folder: folder)
        api.coalescer = coalesce ? ReadCoalescer() : nil
        return (api, transport)
    }

    private static func read(_ api: AgentSwitchAPI, _ path: [String] = ["terminals"], query: [URLQueryItem] = [], etag: String? = nil) async throws -> (String, Int) {
        let (data, response) = try await api.exchange("GET", path, query: query, body: nil, headers: etag.map { ["If-None-Match": $0] } ?? [:])
        return (String(decoding: data, as: UTF8.self), response.statusCode)
    }

    private func kept(_ api: AgentSwitchAPI, _ path: [String] = ["terminals"]) -> String? {
        api.cache?.load(path).map { String(decoding: $0.data, as: UTF8.self) }
    }

    func testAnAnswerFromBeforeThatComesLateIsTheLaterOneAndNotKept() async throws {
        let (api, _) = api([Scripted(wait: .milliseconds(200), body: "old"), Scripted(body: "new")])
        let old = Task { try await ReadsInOrderTests.read(api) }
        try await Task.sleep(for: .milliseconds(30))
        let new = try await ReadsInOrderTests.read(api)
        XCTAssertEqual(new.0, "new")
        XCTAssertEqual(kept(api), "new")
        let late = try await old.value
        XCTAssertEqual(late.0, "new", "the answer sent before, come late, is the later one")
        XCTAssertEqual(kept(api), "new", "and not written over it")
        let things = await api.order?.kept
        XCTAssertEqual(things, 0, "nothing kept once every read is back")
    }

    func testAFailureFromBeforeIsTheLaterAnswer() async throws {
        let (api, _) = api([Scripted(wait: .milliseconds(200), fails: true), Scripted(body: "new")])
        let old = Task { try await ReadsInOrderTests.read(api) }
        try await Task.sleep(for: .milliseconds(30))
        _ = try await ReadsInOrderTests.read(api)
        let late = try await old.value
        XCTAssertEqual(late.0, "new", "no error over what a later read showed")
    }

    func testAnAnswerInItsTurnIsItsOwn() async throws {
        let (api, _) = api([Scripted(wait: .milliseconds(30), body: "first"), Scripted(wait: .milliseconds(120), body: "second")])
        let first = Task { try await ReadsInOrderTests.read(api) }
        try await Task.sleep(for: .milliseconds(10))
        let second = try await ReadsInOrderTests.read(api)
        let one = try await first.value
        XCTAssertEqual(one.0, "first")
        XCTAssertEqual(second.0, "second")
        XCTAssertEqual(kept(api), "second")
    }

    /// Review #2622 ②: a 304 holds only for its asker's copy — the read with none gets words, never the unchanged.
    /// Its own words were of another copy, sent before the 304 for A (review #2699 ②): read again whole.
    func testA304IsNotGivenToAnotherAsker() async throws {
        let (api, transport) = api([Scripted(wait: .milliseconds(150), body: "v1", etag: "\"B\""), Scripted(status: 304, etag: "\"A\""),
                                    Scripted(body: "v2", etag: "\"A\"")])
        let whole = Task { try await ReadsInOrderTests.read(api, ["rooms"]) }
        try await Task.sleep(for: .milliseconds(30))
        let same = try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"")
        XCTAssertEqual(same.1, 304)
        let got = try await whole.value
        XCTAssertEqual(got.1, 200, "words, not an unchanged it had no copy for")
        XCTAssertEqual(got.0, "v2")
        XCTAssertEqual(kept(api, ["rooms"]), "v2")
        XCTAssertEqual(transport.requests.count, 3)

        // Its own words of the copy the 304 said holds: they stand.
        let (again, more) = self.api([Scripted(wait: .milliseconds(150), body: "v1", etag: "\"A\""), Scripted(status: 304, etag: "\"A\"")])
        let first = Task { try await ReadsInOrderTests.read(again, ["rooms"]) }
        try await Task.sleep(for: .milliseconds(30))
        _ = try await ReadsInOrderTests.read(again, ["rooms"], etag: "\"A\"")
        let own = try await first.value
        XCTAssertEqual(own.0, "v1")
        XCTAssertEqual(more.requests.count, 2)
    }

    /// Review #2655: two reads sent with copy A; the older comes back first with B, the later says A is unchanged —
    /// which holds for A, not for B now shown: read whole again.
    func testA304ForACopyNoLongerTheOneTakenIsReadAgainWhole() async throws {
        let (api, transport) = api([Scripted(wait: .milliseconds(40), body: "B", etag: "\"B\""),
                                    Scripted(wait: .milliseconds(150), status: 304, etag: "\"A\""),
                                    Scripted(body: "A", etag: "\"A\"")])
        let old = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
        try await Task.sleep(for: .milliseconds(10))
        let new = try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"")
        let older = try await old.value
        XCTAssertEqual(older.0, "B")
        XCTAssertEqual(new.1, 200)
        XCTAssertEqual(new.0, "A", "read again whole")
        XCTAssertEqual(kept(api, ["rooms"]), "A")
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertNil(transport.requests[2].value(forHTTPHeaderField: "If-None-Match"))

        // The copy taken is the one the 304 holds for: unchanged it is.
        let (again, more) = self.api([Scripted(wait: .milliseconds(40), body: "A", etag: "\"A\""),
                                      Scripted(wait: .milliseconds(150), status: 304, etag: "\"A\"")])
        let first = Task { try await ReadsInOrderTests.read(again, ["rooms"], etag: "\"Z\"") }
        try await Task.sleep(for: .milliseconds(10))
        let second = try await ReadsInOrderTests.read(again, ["rooms"], etag: "\"A\"")
        _ = try await first.value
        XCTAssertEqual(second.1, 304)
        XCTAssertEqual(more.requests.count, 2)
    }

    /// Review #2699 ②: the other way round — the later read says copy A holds, then the earlier one comes back with B:
    /// which is newer is not known, so read whole again.
    func testAnAnswerSentBeforeA304ForAnotherCopyIsReadAgain() async throws {
        let (api, transport) = api([Scripted(wait: .milliseconds(150), body: "B", etag: "\"B\""),
                                    Scripted(status: 304, etag: "\"A\""),
                                    Scripted(body: "A", etag: "\"A\"")])
        let old = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
        try await Task.sleep(for: .milliseconds(20))
        let new = try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"")
        XCTAssertEqual(new.1, 304)
        let late = try await old.value
        XCTAssertEqual(late.0, "A", "read again whole, not B over the A said to hold")
        XCTAssertEqual(kept(api, ["rooms"]), "A")
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertNil(transport.requests[2].value(forHTTPHeaderField: "If-None-Match"))
        let things = await api.order?.kept
        XCTAssertEqual(things, 0)

        // The reading again fails: nothing of B kept meanwhile.
        let (failing, _) = self.api([Scripted(wait: .milliseconds(150), body: "B", etag: "\"B\""), Scripted(status: 304, etag: "\"A\""),
                                     Scripted(fails: true)])
        failing.cache?.clear()
        let first = Task { try await ReadsInOrderTests.read(failing, ["rooms"], etag: "\"A\"") }
        try await Task.sleep(for: .milliseconds(20))
        _ = try await ReadsInOrderTests.read(failing, ["rooms"], etag: "\"A\"")
        do { _ = try await first.value; XCTFail("read again and failed: no B") } catch {}
        XCTAssertNil(kept(failing, ["rooms"]), "B not written while it was read again")
    }

    /// Review #2699 ①: read again on the connection there is now — another address, or none (stopped): nothing goes.
    func testReadAgainOnTheConnectionThereIsNow() async throws {
        let tailscale = APIEndpoint(host: "100.64.0.1", port: 4713, kind: .tailnet)
        for stopped in [false, true] {
            let endpoints = SwitchingEndpoints(lan)
            let script = [Scripted(wait: .milliseconds(40), body: "B", etag: "\"B\""), Scripted(wait: .milliseconds(150), status: 304, etag: "\"A\""),
                          Scripted(body: "A", etag: "\"A\"")]
            let transport = FakeTransport { req, n in
                let s = script[min(n, script.count - 1)]
                await uncancelledSleep(s.wait)
                if n == 1 { endpoints.now.withLock { $0 = stopped ? nil : tailscale } }
                var fields = ["Content-Type": "application/json"]
                if let etag = s.etag { fields["ETag"] = etag }
                return (Data(s.body.utf8), HTTPURLResponse(url: req.url!, statusCode: s.status, httpVersion: "HTTP/1.1", headerFields: fields)!)
            }
            var built = AgentSwitchAPI(endpoints: endpoints, transport: transport, token: "t")
            built.cache = ResponseCache(folder: folder)
            built.coalescer = nil
            let api = built
            let old = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
            try await Task.sleep(for: .milliseconds(10))
            do {
                let new = try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"")
                XCTAssertFalse(stopped, "stopped: no answer")
                XCTAssertEqual(new.0, "A")
                XCTAssertEqual(transport.requests.last?.url?.host, "100.64.0.1", "to the address there is now")
            } catch {
                XCTAssertTrue(stopped, "\(error)")
                XCTAssertEqual(transport.requests.count, 2, "nothing more sent")
            }
            _ = try? await old.value
        }
    }

    /// Review #2622 ①: numbered where the read goes out; one shared takes what it comes to.
    func testThoseSharingAReadTakeWhatItComesTo() async throws {
        let (api, transport) = api([Scripted(wait: .milliseconds(200), body: "v0", etag: "\"0\""), Scripted(body: "v1", etag: "\"1\"")], coalesce: true)
        let first = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
        try await Task.sleep(for: .milliseconds(20))
        let whole = try await ReadsInOrderTests.read(api, ["rooms"])
        let joined = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
        let one = try await first.value
        let three = try await joined.value
        XCTAssertEqual(whole.0, "v1")
        XCTAssertEqual(one.0, "v1")
        XCTAssertEqual(three.0, "v1", "the one that joined it, the same")
        XCTAssertEqual(kept(api, ["rooms"]), "v1")
        XCTAssertEqual(transport.requests.count, 2)
    }

    /// Review #2623: kept while a read before it is on its way, whatever else is read meanwhile.
    func testTheLaterAnswerIsKeptWhileOneBeforeIsOnItsWay() async throws {
        let (api, _) = api([Scripted(wait: .milliseconds(400), body: "v0"), Scripted(body: "v1")])
        let old = Task { try await ReadsInOrderTests.read(api, ["rooms"]) }
        try await Task.sleep(for: .milliseconds(20))
        _ = try await ReadsInOrderTests.read(api, ["rooms"])
        for i in 0..<60 { _ = try await ReadsInOrderTests.read(api, ["rooms", "r\(i)"]) }
        let late = try await old.value
        XCTAssertEqual(late.0, "v1")
        XCTAssertEqual(kept(api, ["rooms"]), "v1")
        let things = await api.order?.kept
        XCTAssertEqual(things, 0)
    }

    /// Review #2624: a thing is the path and query as they go out.
    func testReadsAskingForOtherThingsAreTheirOwn() async throws {
        let (api, _) = api([Scripted(wait: .milliseconds(150), body: "with the ampersand"), Scripted(body: "docs")])
        let first = Task {
            try await ReadsInOrderTests.read(api, ["files"], query: [URLQueryItem(name: "path", value: "/docs&hidden=1"), URLQueryItem(name: "hidden", value: "0")])
        }
        try await Task.sleep(for: .milliseconds(20))
        let second = try await ReadsInOrderTests.read(api, ["files"], query: [URLQueryItem(name: "path", value: "/docs"), URLQueryItem(name: "hidden", value: "1")])
        let one = try await first.value
        XCTAssertEqual(second.0, "docs")
        XCTAssertEqual(one.0, "with the ampersand")
    }

    /// An address as the test says, or none (stopped).
    final class SwitchingEndpoints: EndpointProviding, @unchecked Sendable {
        let now: LockedBox<APIEndpoint?>
        init(_ endpoint: APIEndpoint) { now = LockedBox(endpoint) }
        func endpoint() async throws -> APIEndpoint {
            guard let endpoint = now.value else { throw APIError.offline }
            return endpoint
        }
        func reportFailure(_ endpoint: APIEndpoint) async {}
    }

    func testAnErrorOfTheMacMomentIsNoAnswerToGiveAnother() async throws {
        let (api, _) = api([Scripted(wait: .milliseconds(150), body: "v0"), Scripted(status: 503, body: #"{"error":"busy"}"#)])
        let old = Task { try await ReadsInOrderTests.read(api) }
        try await Task.sleep(for: .milliseconds(20))
        let busy = try await ReadsInOrderTests.read(api)
        XCTAssertEqual(busy.1, 503)
        let got = try await old.value
        XCTAssertEqual(got.0, "v0", "a 503 says nothing of what is there")
    }

    /// Review #2745: the same read on the network that went, slower, after one on the new network heard copy A holds —
    /// its failure or a 503 is not given, the 304 is; one that asked about another copy keeps what it came to.
    func testTroubleAfterA304ForTheSameCopyIsThat304() async throws {
        for slow in [Scripted(wait: .milliseconds(140), fails: true), Scripted(wait: .milliseconds(140), error: .unreachable),
                     Scripted(wait: .milliseconds(140), status: 503, body: #"{"error":"busy"}"#)] {
            let (api, _) = api([slow, Scripted(status: 304, etag: "\"A\"")])
            let old = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
            try await Task.sleep(for: .milliseconds(20))
            let new = try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"")
            XCTAssertEqual(new.1, 304)
            let got: (String, Int)
            do { got = try await old.value } catch { return XCTFail("\(slow.status): the old trouble given: \(error)") }
            XCTAssertEqual(got.1, 304, "\(slow.status): the 304 said for A, not the old trouble")
            let things = await api.order?.kept
            XCTAssertEqual(things, 0)
        }
        let (other, _) = api([Scripted(wait: .milliseconds(140), fails: true), Scripted(wait: .zero, status: 503, body: #"{"error":"busy"}"#),
                              Scripted(status: 304, etag: "\"A\"")])
        let failing = Task { try await ReadsInOrderTests.read(other, ["rooms"], etag: "\"Z\"") }
        try await Task.sleep(for: .milliseconds(20))
        let own = try await ReadsInOrderTests.read(other, ["rooms"], etag: "\"A\"")
        XCTAssertEqual(own.1, 503, "answered before the 304 was heard: its own")
        _ = try await ReadsInOrderTests.read(other, ["rooms"], etag: "\"A\"")
        do { _ = try await failing.value; XCTFail("asked about Z: its own failure") } catch {}
    }

    /// Review #2794: after the same 304, trouble that is not the network's — a certificate not the paired one, the
    /// device no longer let in — is the old read's own, never hidden behind the 304.
    func testTroubleNotOfTheNetworkAfterA304IsItsOwn() async throws {
        for trouble in [APIError.pinMismatch(seen: "ab12"), .unauthorized] {
            let (api, _) = api([Scripted(wait: .milliseconds(140), error: trouble), Scripted(status: 304, etag: "\"A\"")])
            let old = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
            try await Task.sleep(for: .milliseconds(20))
            let new = try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"")
            XCTAssertEqual(new.1, 304)
            do {
                let got = try await old.value
                XCTFail("\(trouble): hidden behind the 304, given \(got.1)")
            } catch {
                XCTAssertEqual(error as? APIError, trouble)
            }
            let things = await api.order?.kept
            XCTAssertEqual(things, 0)
        }
    }

    /// Review #2725 (Android's #2652): a first reading of the rooms, read again as often as it may be and each time
    /// overtaken by a later 304 for copy A, gives nothing it knows to be old — not B, not an old 404 read as a Mac
    /// without Chat Room: nothing new, and nothing kept.
    func testAReadStillOvertakenAfterItsTriesGivesNothingNew() async throws {
        for (status, body) in [(200, #"{"rooms":[]}"#), (404, #"{"error":"not found"}"#)] {
            let transport = FakeTransport { req, _ in
                if req.value(forHTTPHeaderField: "If-None-Match") == "\"A\"" {
                    return (Data(), HTTPURLResponse(url: req.url!, statusCode: 304, httpVersion: "HTTP/1.1", headerFields: ["ETag": "\"A\""])!)
                }
                await uncancelledSleep(.milliseconds(120))
                return (Data(body.utf8), HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                                         headerFields: ["ETag": "\"B\"", "Content-Type": "application/json"])!)
            }
            var built = AgentSwitchAPI(endpoints: RotatingEndpoints([lan]), transport: transport, token: "t")
            built.cache = ResponseCache(folder: folder.appendingPathComponent("\(status)", isDirectory: true))
            let api = built
            let old = Task { try await api.rooms(etag: nil) }
            // A page with copy A reads on, answered while each of the old one's readings is out.
            let later = Task {
                while !Task.isCancelled {
                    _ = try? await api.rooms(etag: "\"A\"")
                    try? await Task.sleep(for: .milliseconds(30))
                }
            }
            let got: (list: RoomList, etag: String?)?
            do { got = try await old.value } catch {
                later.cancel()
                return XCTFail("\(status): an old answer given as \(error)")
            }
            later.cancel()
            _ = await later.value
            XCTAssertNil(got, "\(status): nothing new — the page keeps what it shows")
            XCTAssertEqual(transport.requests.filter { $0.value(forHTTPHeaderField: "If-None-Match") == nil }.count, 3,
                           "\(status): read whole three times, then let go")
            XCTAssertNil(api.cache?.load(["rooms"]), "\(status): B not kept")
            let things = await api.order?.kept
            XCTAssertEqual(things, 0)
        }
    }
}
