import XCTest
@testable import AgentSwitchKit

/// Reads of one thing taken in the order they were sent (review #2639, #2655; as Android's #2590, #2593, #2622–#2624).
/// No clock decides which goes first (lead #3073: GitHub's machines are slow, and reads put in order by milliseconds
/// came out of it): the test waits until a request is out, and lets each answer go when it means to.
final class ReadsInOrderTests: XCTestCase {
    private let lan = APIEndpoint(host: "192.168.1.5", port: 4713, kind: .lan)
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("reads-in-order-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Each request by its number as it goes out: whether it is out yet, and its answer held until the test lets it go.
    final class Gates: @unchecked Sendable {
        private let lock = NSLock()
        private var sent: Set<Int> = []
        private var opened: Set<Int> = []
        private var allOpen = false
        private var ended = false
        private var waits = 0
        private var sentWaiters: [Int: [(id: Int, go: CheckedContinuation<Void, Never>)]] = [:]
        private var openWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

        /// Request `n` is out (the transport has it); `held`: its answer waits for `open(n)`.
        func pass(_ n: Int, held: Bool) async {
            let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                sent.insert(n)
                return (sentWaiters.removeValue(forKey: n) ?? []).map(\.go)
            }
            ready.forEach { $0.resume() }
            guard held else { return }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let go = lock.withLock { () -> Bool in
                    if allOpen || opened.contains(n) { return true }
                    openWaiters[n, default: []].append(c)
                    return false
                }
                if go { c.resume() }
            }
        }

        /// Until request `n` is out, and whether it is: not if the reads are over first (`end()`), or, a fault, nothing
        /// went for `limit` — so a wrong count fails the test and does not hang it (lead #3088).
        @discardableResult
        func out(_ n: Int, within limit: Duration = .seconds(10)) async -> Bool {
            var timer: Task<Void, Never>?
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let id = lock.withLock { () -> Int? in
                    if sent.contains(n) || ended { return nil }
                    waits += 1
                    sentWaiters[n, default: []].append((waits, c))
                    return waits
                }
                guard let id else { return c.resume() }
                timer = Task {
                    try? await Task.sleep(for: limit)
                    self.stopWaiting(n, id)
                }
            }
            timer?.cancel()
            return lock.withLock { sent.contains(n) }
        }

        private func stopWaiting(_ n: Int, _ id: Int) {
            let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                guard let i = sentWaiters[n]?.firstIndex(where: { $0.id == id }) else { return nil }
                return sentWaiters[n]?.remove(at: i).go
            }
            waiter?.resume()
        }

        /// The reads are over: nothing more goes out, so no one waits for it.
        func end() {
            let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                ended = true
                defer { sentWaiters = [:] }
                return sentWaiters.values.flatMap { $0.map(\.go) }
            }
            ready.forEach { $0.resume() }
        }

        /// Request `n`'s answer goes.
        func open(_ n: Int) {
            let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                opened.insert(n)
                return openWaiters.removeValue(forKey: n) ?? []
            }
            ready.forEach { $0.resume() }
        }

        /// Every answer goes, those held now and any after.
        func openAll() {
            let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                allOpen = true
                defer { openWaiters = [:] }
                return openWaiters.values.flatMap { $0 }
            }
            ready.forEach { $0.resume() }
        }
    }

    /// One answer per request, in the order they go out: a status and words (and an ETag), or a failure; `held`: not
    /// until the test lets it go.
    private struct Scripted: Sendable {
        var held = false
        var status = 200
        var body = ""
        var etag: String?
        var fails = false
        var error: APIError?
    }

    private func api(_ script: [Scripted], coalescer: ReadCoalescer? = nil, endpoints: EndpointProviding? = nil) -> (AgentSwitchAPI, FakeTransport, Gates) {
        let gates = Gates()
        let transport = FakeTransport { req, n in
            let s = n < script.count ? script[n] : Scripted(body: "more")
            await gates.pass(n, held: s.held)
            if s.fails { throw APIError.transport("the network went") }
            if let error = s.error { throw error }
            var fields = ["Content-Type": "application/json"]
            if let etag = s.etag { fields["ETag"] = etag }
            return (Data(s.body.utf8), HTTPURLResponse(url: req.url!, statusCode: s.status, httpVersion: "HTTP/1.1", headerFields: fields)!)
        }
        var api = AgentSwitchAPI(endpoints: endpoints ?? RotatingEndpoints([lan]), transport: transport, token: "t")
        api.cache = ResponseCache(folder: folder)
        api.coalescer = coalescer
        return (api, transport, gates)
    }

    private static func read(_ api: AgentSwitchAPI, _ path: [String] = ["terminals"], query: [URLQueryItem] = [], etag: String? = nil) async throws -> (String, Int) {
        let (data, response) = try await api.exchange("GET", path, query: query, body: nil, headers: etag.map { ["If-None-Match": $0] } ?? [:])
        return (String(decoding: data, as: UTF8.self), response.statusCode)
    }

    private func kept(_ api: AgentSwitchAPI, _ path: [String] = ["terminals"]) -> String? {
        api.cache?.load(path).map { String(decoding: $0.data, as: UTF8.self) }
    }

    func testAnAnswerFromBeforeThatComesLateIsTheLaterOneAndNotKept() async throws {
        let (api, _, gates) = api([Scripted(held: true, body: "old"), Scripted(body: "new")])
        let old = Task { try await ReadsInOrderTests.read(api) }
        await gates.out(0)
        let new = try await ReadsInOrderTests.read(api)
        XCTAssertEqual(new.0, "new")
        XCTAssertEqual(kept(api), "new")
        gates.open(0)
        let late = try await old.value
        XCTAssertEqual(late.0, "new", "the answer sent before, come late, is the later one")
        XCTAssertEqual(kept(api), "new", "and not written over it")
        let things = await api.order?.kept
        XCTAssertEqual(things, 0, "nothing kept once every read is back")
    }

    func testAFailureFromBeforeIsTheLaterAnswer() async throws {
        let (api, _, gates) = api([Scripted(held: true, fails: true), Scripted(body: "new")])
        let old = Task { try await ReadsInOrderTests.read(api) }
        await gates.out(0)
        _ = try await ReadsInOrderTests.read(api)
        gates.open(0)
        let late = try await old.value
        XCTAssertEqual(late.0, "new", "no error over what a later read showed")
    }

    func testAnAnswerInItsTurnIsItsOwn() async throws {
        let (api, _, gates) = api([Scripted(held: true, body: "first"), Scripted(held: true, body: "second")])
        let first = Task { try await ReadsInOrderTests.read(api) }
        await gates.out(0)
        let second = Task { try await ReadsInOrderTests.read(api) }
        await gates.out(1)
        gates.open(0)
        let one = try await first.value
        XCTAssertEqual(one.0, "first")
        gates.open(1)
        let two = try await second.value
        XCTAssertEqual(two.0, "second")
        XCTAssertEqual(kept(api), "second")
    }

    /// Review #2622 ②: a 304 holds only for its asker's copy — the read with none gets words, never the unchanged.
    /// Its own words were of another copy, sent before the 304 for A (review #2699 ②): read again whole.
    func testA304IsNotGivenToAnotherAsker() async throws {
        let (api, transport, gates) = api([Scripted(held: true, body: "v1", etag: "\"B\""), Scripted(status: 304, etag: "\"A\""),
                                           Scripted(body: "v2", etag: "\"A\"")])
        let whole = Task { try await ReadsInOrderTests.read(api, ["rooms"]) }
        await gates.out(0)
        let same = try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"")
        XCTAssertEqual(same.1, 304)
        gates.open(0)
        let got = try await whole.value
        XCTAssertEqual(got.1, 200, "words, not an unchanged it had no copy for")
        XCTAssertEqual(got.0, "v2")
        XCTAssertEqual(kept(api, ["rooms"]), "v2")
        XCTAssertEqual(transport.requests.count, 3)

        // Its own words of the copy the 304 said holds: they stand.
        let (again, more, held) = self.api([Scripted(held: true, body: "v1", etag: "\"A\""), Scripted(status: 304, etag: "\"A\"")])
        let first = Task { try await ReadsInOrderTests.read(again, ["rooms"]) }
        await held.out(0)
        _ = try await ReadsInOrderTests.read(again, ["rooms"], etag: "\"A\"")
        held.open(0)
        let own = try await first.value
        XCTAssertEqual(own.0, "v1")
        XCTAssertEqual(more.requests.count, 2)
    }

    /// Review #2655: two reads sent with copy A; the older comes back first with B, the later says A is unchanged —
    /// which holds for A, not for B now shown: read whole again.
    func testA304ForACopyNoLongerTheOneTakenIsReadAgainWhole() async throws {
        let (api, transport, gates) = api([Scripted(held: true, body: "B", etag: "\"B\""),
                                           Scripted(held: true, status: 304, etag: "\"A\""),
                                           Scripted(body: "A", etag: "\"A\"")])
        let old = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
        await gates.out(0)
        let new = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
        await gates.out(1)
        gates.open(0)
        let older = try await old.value
        XCTAssertEqual(older.0, "B")
        gates.open(1)
        let newer = try await new.value
        XCTAssertEqual(newer.1, 200)
        XCTAssertEqual(newer.0, "A", "read again whole")
        XCTAssertEqual(kept(api, ["rooms"]), "A")
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertNil(transport.requests[2].value(forHTTPHeaderField: "If-None-Match"))

        // The copy taken is the one the 304 holds for: unchanged it is.
        let (again, more, held) = self.api([Scripted(held: true, body: "A", etag: "\"A\""),
                                            Scripted(held: true, status: 304, etag: "\"A\"")])
        let first = Task { try await ReadsInOrderTests.read(again, ["rooms"], etag: "\"Z\"") }
        await held.out(0)
        let second = Task { try await ReadsInOrderTests.read(again, ["rooms"], etag: "\"A\"") }
        await held.out(1)
        held.open(0)
        _ = try await first.value
        held.open(1)
        let two = try await second.value
        XCTAssertEqual(two.1, 304)
        XCTAssertEqual(more.requests.count, 2)
    }

    /// Review #2699 ②: the other way round — the later read says copy A holds, then the earlier one comes back with B:
    /// which is newer is not known, so read whole again.
    func testAnAnswerSentBeforeA304ForAnotherCopyIsReadAgain() async throws {
        let (api, transport, gates) = api([Scripted(held: true, body: "B", etag: "\"B\""),
                                           Scripted(status: 304, etag: "\"A\""),
                                           Scripted(body: "A", etag: "\"A\"")])
        let old = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
        await gates.out(0)
        let new = try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"")
        XCTAssertEqual(new.1, 304)
        gates.open(0)
        let late = try await old.value
        XCTAssertEqual(late.0, "A", "read again whole, not B over the A said to hold")
        XCTAssertEqual(kept(api, ["rooms"]), "A")
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertNil(transport.requests[2].value(forHTTPHeaderField: "If-None-Match"))
        let things = await api.order?.kept
        XCTAssertEqual(things, 0)

        // The reading again fails: nothing of B kept meanwhile.
        let (failing, _, held) = self.api([Scripted(held: true, body: "B", etag: "\"B\""), Scripted(status: 304, etag: "\"A\""),
                                           Scripted(fails: true)])
        failing.cache?.clear()
        let first = Task { try await ReadsInOrderTests.read(failing, ["rooms"], etag: "\"A\"") }
        await held.out(0)
        _ = try await ReadsInOrderTests.read(failing, ["rooms"], etag: "\"A\"")
        held.open(0)
        do { _ = try await first.value; XCTFail("read again and failed: no B") } catch {}
        XCTAssertNil(kept(failing, ["rooms"]), "B not written while it was read again")
    }

    /// Review #2699 ①: read again on the connection there is now — another address, or none (stopped): nothing goes.
    func testReadAgainOnTheConnectionThereIsNow() async throws {
        let tailscale = APIEndpoint(host: "100.64.0.1", port: 4713, kind: .tailnet)
        for stopped in [false, true] {
            let endpoints = SwitchingEndpoints(lan)
            let (api, transport, gates) = api([Scripted(held: true, body: "B", etag: "\"B\""), Scripted(held: true, status: 304, etag: "\"A\""),
                                               Scripted(body: "A", etag: "\"A\"")], endpoints: endpoints)
            let old = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
            await gates.out(0)
            let new = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
            await gates.out(1)
            // The older back first with B; then, the connection changed meanwhile, the later says A holds.
            gates.open(0)
            _ = try? await old.value
            endpoints.now.withLock { $0 = stopped ? nil : tailscale }
            gates.open(1)
            do {
                let got = try await new.value
                XCTAssertFalse(stopped, "stopped: no answer")
                XCTAssertEqual(got.0, "A")
                XCTAssertEqual(transport.requests.last?.url?.host, "100.64.0.1", "to the address there is now")
            } catch {
                XCTAssertTrue(stopped, "\(error)")
                XCTAssertEqual(transport.requests.count, 2, "nothing more sent")
            }
        }
    }

    /// Review #2622 ①: numbered where the read goes out; one shared takes what it comes to.
    func testThoseSharingAReadTakeWhatItComesTo() async throws {
        let shares = expectation(description: "the third read shares the first, on its way")
        let (api, transport, gates) = api([Scripted(held: true, body: "v0", etag: "\"0\""), Scripted(body: "v1", etag: "\"1\"")],
                                          coalescer: ReadCoalescer(joined: { _ in shares.fulfill() }))
        let first = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
        await gates.out(0)
        let whole = try await ReadsInOrderTests.read(api, ["rooms"])
        let joined = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
        // The first's answer goes once the third has joined it, as the coalescer says (lead #3088); the time limit is
        // only for a fault, where it never joins.
        await fulfillment(of: [shares], timeout: 10)
        gates.open(0)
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
        let (api, _, gates) = api([Scripted(held: true, body: "v0"), Scripted(body: "v1")])
        let old = Task { try await ReadsInOrderTests.read(api, ["rooms"]) }
        await gates.out(0)
        _ = try await ReadsInOrderTests.read(api, ["rooms"])
        for i in 0..<60 { _ = try await ReadsInOrderTests.read(api, ["rooms", "r\(i)"]) }
        gates.open(0)
        let late = try await old.value
        XCTAssertEqual(late.0, "v1")
        XCTAssertEqual(kept(api, ["rooms"]), "v1")
        let things = await api.order?.kept
        XCTAssertEqual(things, 0)
    }

    /// Review #2624: a thing is the path and query as they go out.
    func testReadsAskingForOtherThingsAreTheirOwn() async throws {
        let (api, _, gates) = api([Scripted(held: true, body: "with the ampersand"), Scripted(body: "docs")])
        let first = Task {
            try await ReadsInOrderTests.read(api, ["files"], query: [URLQueryItem(name: "path", value: "/docs&hidden=1"), URLQueryItem(name: "hidden", value: "0")])
        }
        await gates.out(0)
        let second = try await ReadsInOrderTests.read(api, ["files"], query: [URLQueryItem(name: "path", value: "/docs"), URLQueryItem(name: "hidden", value: "1")])
        gates.open(0)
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
        let (api, _, gates) = api([Scripted(held: true, body: "v0"), Scripted(status: 503, body: #"{"error":"busy"}"#)])
        let old = Task { try await ReadsInOrderTests.read(api) }
        await gates.out(0)
        let busy = try await ReadsInOrderTests.read(api)
        XCTAssertEqual(busy.1, 503)
        gates.open(0)
        let got = try await old.value
        XCTAssertEqual(got.0, "v0", "a 503 says nothing of what is there")
    }

    /// Review #2745: the same read on the network that went, slower, after one on the new network heard copy A holds —
    /// its failure or a 503 is not given, the 304 is; one that asked about another copy keeps what it came to.
    func testTroubleAfterA304ForTheSameCopyIsThat304() async throws {
        for slow in [Scripted(held: true, fails: true), Scripted(held: true, error: .unreachable),
                     Scripted(held: true, status: 503, body: #"{"error":"busy"}"#)] {
            let (api, _, gates) = api([slow, Scripted(status: 304, etag: "\"A\"")])
            let old = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
            await gates.out(0)
            let new = try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"")
            XCTAssertEqual(new.1, 304)
            gates.open(0)
            let got: (String, Int)
            do { got = try await old.value } catch { return XCTFail("\(slow.status): the old trouble given: \(error)") }
            XCTAssertEqual(got.1, 304, "\(slow.status): the 304 said for A, not the old trouble")
            let things = await api.order?.kept
            XCTAssertEqual(things, 0)
        }
        let (other, _, gates) = api([Scripted(held: true, fails: true), Scripted(status: 503, body: #"{"error":"busy"}"#),
                                     Scripted(status: 304, etag: "\"A\"")])
        let failing = Task { try await ReadsInOrderTests.read(other, ["rooms"], etag: "\"Z\"") }
        await gates.out(0)
        let own = try await ReadsInOrderTests.read(other, ["rooms"], etag: "\"A\"")
        XCTAssertEqual(own.1, 503, "answered before the 304 was heard: its own")
        _ = try await ReadsInOrderTests.read(other, ["rooms"], etag: "\"A\"")
        gates.open(0)
        do { _ = try await failing.value; XCTFail("asked about Z: its own failure") } catch {}
    }

    /// Review #2794: after the same 304, trouble that is not the network's — a certificate not the paired one, the
    /// device no longer let in — is the old read's own, never hidden behind the 304.
    func testTroubleNotOfTheNetworkAfterA304IsItsOwn() async throws {
        for trouble in [APIError.pinMismatch(seen: "ab12"), .unauthorized] {
            let (api, _, gates) = api([Scripted(held: true, error: trouble), Scripted(status: 304, etag: "\"A\"")])
            let old = Task { try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"") }
            await gates.out(0)
            let new = try await ReadsInOrderTests.read(api, ["rooms"], etag: "\"A\"")
            XCTAssertEqual(new.1, 304)
            gates.open(0)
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
            // The whole readings (no copy) by a count of their own, each held; the reads with copy A answered at once.
            let gates = Gates()
            let wholes = LockedBox(0)
            let transport = FakeTransport { req, _ in
                if req.value(forHTTPHeaderField: "If-None-Match") == "\"A\"" {
                    return (Data(), HTTPURLResponse(url: req.url!, statusCode: 304, httpVersion: "HTTP/1.1", headerFields: ["ETag": "\"A\""])!)
                }
                let k = wholes.withLock { $0 += 1; return $0 - 1 }
                await gates.pass(k, held: true)
                return (Data(body.utf8), HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                                         headerFields: ["ETag": "\"B\"", "Content-Type": "application/json"])!)
            }
            var built = AgentSwitchAPI(endpoints: RotatingEndpoints([lan]), transport: transport, token: "t")
            built.cache = ResponseCache(folder: folder.appendingPathComponent("\(status)", isDirectory: true))
            let api = built
            let old = Task {
                defer { gates.end() }
                return try await api.rooms(etag: nil)
            }
            // A page with copy A reads on, answered while each of the old one's readings is out. Fewer readings than
            // that (a fault): the wait for the next ends with the old one, and the count says so (lead #3088).
            for k in 0..<3 {
                guard await gates.out(k) else {
                    XCTFail("\(status): read whole \(wholes.value) times, not 3")
                    break
                }
                _ = try? await api.rooms(etag: "\"A\"")
                gates.open(k)
            }
            // Readings more than it may (a fault): answered at once, so the count says so and nothing hangs.
            gates.openAll()
            let got: (list: RoomList, etag: String?)?
            do { got = try await old.value } catch {
                return XCTFail("\(status): an old answer given as \(error)")
            }
            XCTAssertNil(got, "\(status): nothing new — the page keeps what it shows")
            XCTAssertEqual(transport.requests.filter { $0.value(forHTTPHeaderField: "If-None-Match") == nil }.count, 3,
                           "\(status): read whole three times, then let go")
            XCTAssertNil(api.cache?.load(["rooms"]), "\(status): B not kept")
            let things = await api.order?.kept
            XCTAssertEqual(things, 0)
        }
    }
}
