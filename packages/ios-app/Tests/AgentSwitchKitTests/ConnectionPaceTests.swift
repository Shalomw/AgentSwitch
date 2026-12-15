import XCTest
@testable import AgentSwitchKit

/// Lead #2490 (plan 1 to 3), the same rules on Android (#2499, #2503): the line's four words and its second, the
/// retry pace, no network, a network change that keeps what works, the count starting again in front.
final class ConnectionPaceTests: XCTestCase {
    private let book = PairingPayload.sample()
    private let lan = APIEndpoint(host: "192.168.1.5", port: 4713, kind: .lan)
    private let tailnet = APIEndpoint(host: "100.101.102.103", port: 4713, kind: .tailnet)
    private let wifi = NetworkPathSnapshot(satisfied: true, interfaces: ["wifi:en0"])
    private let cellular = NetworkPathSnapshot(satisfied: true, interfaces: ["cellular:pdp_ip0"])
    private let none = NetworkPathSnapshot(satisfied: false, interfaces: [])

    // MARK: - retry pace

    func testTheRetryPaceIsAtOnceThenOneOneTwoFourThenEightWithAFifthEitherWay() {
        let pace = RetrySchedule.standard
        XCTAssertEqual(pace.delay(afterFailures: 0, random: 0.9), .zero, "the try when the trouble begins: at once, no jitter")
        XCTAssertEqual((1...8).map { pace.delay(afterFailures: $0, random: 0.5) }, [1, 1, 2, 4, 8, 8, 8, 8].map { Duration.seconds($0) })
        XCTAssertEqual(pace.delay(afterFailures: 5, random: 0), .milliseconds(6400), "80 %")
        XCTAssertEqual(pace.delay(afterFailures: 5, random: 1), .milliseconds(9600), "120 %")
        XCTAssertEqual(pace.delay(afterFailures: 1, random: 0), .milliseconds(800))
        XCTAssertEqual(pace.delay(afterFailures: 2, random: 1), .milliseconds(1200))
    }

    func testTheManagerWaitsOnThatPace() async throws {
        let waits = Waits()
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: FakeProber([:]), random: { 0.5 }, wait: waits.pass)
        _ = try? await manager.endpoint()
        try await waits.until(7)
        await manager.stop()
        XCTAssertEqual(Array(waits.asked.prefix(7)), [1, 1, 2, 4, 8, 8, 8].map { Duration.seconds($0) })
    }

    // MARK: - no network

    func testNoNetworkTriesNothingAndItsReturnTriesAtOnce() async throws {
        let prober = FakeProber([:])
        let waits = Waits()
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, wait: waits.hold)
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(none)
        let waiting = await awaitState(manager) { $0 == .waitingForNetwork }
        XCTAssertEqual(waiting, .waitingForNetwork)
        do { _ = try await manager.endpoint(); XCTFail("no network: fails at once") } catch { XCTAssertEqual(error as? APIError, .offline) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(prober.probed, [], "nothing tried without a network")
        XCTAssertEqual(waits.asked, [], "and no retry waiting")

        prober.set("192.168.1.5", .ok)
        paths.emit(wifi)
        let back = await awaitState(manager) { $0.endpoint != nil }
        XCTAssertEqual(back, .connected(lan), "back: at once, not at the next retry")
        await manager.stop()
    }

    func testTheNetworkGoingKeepsTheAddressForItsReturn() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(10))
        _ = try await manager.endpoint()
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        paths.emit(none)
        _ = await awaitState(manager) { $0 == .waitingForNetwork }
        let gone = await manager.status
        XCTAssertEqual(ConnectionProgress().phase(gone), .waitingForNetwork)
        paths.emit(wifi)
        let back = await awaitState(manager) { $0.endpoint != nil }
        XCTAssertEqual(back, .connected(lan))
        let status = await manager.status
        XCTAssertTrue(status.updating, "the pages have nothing of it since the network went")
        await manager.stop()
    }

    func testARefusedPairingIsSaidOverNoNetwork() async {
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: FakeProber(["192.168.1.5": .unauthorized]))
        _ = try? await manager.endpoint()
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(none)
        try? await Task.sleep(for: .milliseconds(50))
        let state = await manager.current
        XCTAssertEqual(state, .unauthorized, "the user's to act on, network or not")
        await manager.stop()
    }

    // MARK: - a network change

    func testANetworkChangeKeepsTheAddressWhileAnotherIsLookedFor() async throws {
        let prober = FakeProber(["192.168.1.5": .ok, "100.101.102.103": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(10))
        _ = try await manager.endpoint()
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        let seen = Seen(await manager.states())
        prober.set("192.168.1.5", .unreachable("cellular now"))
        paths.emit(wifi)
        paths.emit(cellular)
        let tailnet = self.tailnet
        let moved = await awaitState(manager) { $0 == .connected(tailnet) }
        XCTAssertEqual(moved, .connected(tailnet), "another address chosen: changed to it")
        try await seen.until { $0.last == .connected(tailnet) }
        XCTAssertEqual(seen.states, [.connected(lan), .connected(tailnet)], "never without one meanwhile: no Connecting")
        await manager.stop()
    }

    func testTheAddressInUseIsLeftWhereNothingBetterIsFound() async throws {
        let prober = FakeProber(["192.168.1.5": .ok], delays: ["192.168.1.5": .milliseconds(150)])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(10))
        let e = try await manager.endpoint()
        await manager.reportAnswer(e, seconds: 0.01)
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        let seen = Seen(await manager.states())
        let before = prober.probed.count
        paths.emit(wifi)
        paths.emit(NetworkPathSnapshot(satisfied: true, interfaces: ["other:utun4", "wifi:en0"]))
        while prober.probed.count == before { try await Task.sleep(for: .milliseconds(5)) }
        let meanwhile = try await manager.endpoint()
        XCTAssertEqual(meanwhile, lan, "a request while it looks goes to the address in use")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(seen.states, [.connected(lan)], "the same chosen again: kept, nothing said")
        let status = await manager.status
        XCTAssertFalse(status.updating)
        await manager.stop()
    }

    func testNoneChosenTheAddressInUseIsAskedTwiceBeforeItIsLeft() async throws {
        // The selection's probe of the LAN address is lost; its own /healthz then answers.
        let prober = SequencedProber(["192.168.1.5": [.ok, .unreachable("lost"), .ok]])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(10))
        _ = try await manager.endpoint()
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        let seen = Seen(await manager.states())
        paths.emit(wifi)
        paths.emit(cellular)
        while prober.probed.filter({ $0 == "192.168.1.5" }).count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(seen.states, [.connected(lan)], "it answers: kept")

        // Neither the selection nor two /healthz: only now Connecting, and the next try after a second.
        let waits = Waits()
        let gone = SequencedProber(["192.168.1.5": [.ok]])
        let second = ConnectionManager(book: book, token: "t", discovery: nil, prober: gone, settleDelay: .milliseconds(10), random: { 0.5 }, wait: waits.hold)
        _ = try await second.endpoint()
        gone.then("192.168.1.5", [.unreachable("gone")])
        let paths2 = ScriptedPaths()
        await second.startMonitoring(paths2)
        paths2.emit(wifi)
        paths2.emit(cellular)
        let lost = await awaitState(second) { $0 == .unreachable }
        XCTAssertEqual(lost, .unreachable)
        XCTAssertEqual(gone.probed.filter { $0 == "192.168.1.5" }.count, 4, "the first selection, this one, two /healthz")
        try await waits.until(1)
        XCTAssertEqual(waits.asked, [.seconds(1)])
        await manager.stop()
        await second.stop()
    }

    // MARK: - rounds (review #2531, #2532, #2536: the same timings as Android's)

    func testNoNetworkAFrontCheckOrASelectionAskedTriesNothing() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        _ = try await manager.endpoint()
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        paths.emit(none)
        _ = await awaitState(manager) { $0 == .waitingForNetwork }
        let before = prober.probed.count
        do { _ = try await manager.endpoint(); XCTFail("no network: not the address from before") } catch { XCTAssertEqual(error as? APIError, .offline) }
        let checked = await manager.verify()
        let asked = await manager.reselect()
        XCTAssertEqual([checked, asked], [.waitingForNetwork, .waitingForNetwork])
        XCTAssertEqual(prober.probed.count, before, "nothing probed")
        await manager.stop()
    }

    func testTheNetworkGoingWhileAChangeSettlesTriesNothing() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(100))
        _ = try await manager.endpoint()
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        let before = prober.probed.count
        paths.emit(wifi)
        paths.emit(cellular)
        paths.emit(none)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(prober.probed.count, before, "the change never settled: the network went first")
        let state = await manager.current
        XCTAssertEqual(state, .waitingForNetwork)
        await manager.stop()
    }

    func testAnAddressGivenUpIsReplacedWithoutAnyoneAsking() async throws {
        let prober = FakeProber(["192.168.1.5": .ok, "100.101.102.103": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        let home = try await manager.endpoint()
        prober.set("192.168.1.5", .unreachable("gone"))
        for _ in 0..<LinkHealth.strikesToDrop { await manager.reportFailure(home) }
        let found = await awaitState(manager) { $0.endpoint != nil }
        XCTAssertEqual(found, .connected(tailnet), "selected by itself, no request made")
        await manager.stop()
    }

    func testANewNetworkSelectsAfreshAndALateAnswerFromTheOldOneIsLetGo() async throws {
        let prober = LateFirstProber(lateHost: "192.168.1.5", after: .milliseconds(400))
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        let first = Task { await manager.reselect() }
        try await Task.sleep(for: .milliseconds(50))
        paths.emit(none)
        try await Task.sleep(for: .milliseconds(50))
        let clock = ContinuousClock()
        let start = clock.now
        paths.emit(cellular)
        let found = await awaitState(manager) { $0.endpoint != nil }
        XCTAssertEqual(found, .connected(tailnet))
        XCTAssertLessThan(clock.now - start, .milliseconds(250), "its own round, not the old one's wait")
        _ = await first.value
        try await Task.sleep(for: .milliseconds(450))
        let state = await manager.current
        XCTAssertEqual(state, .connected(tailnet), "the old round's late answer does not take it back")
        await manager.stop()
    }

    func testAnotherNetworkSelectsAfreshToo() async throws {
        let prober = LateFirstProber(lateHost: "192.168.1.5", after: .milliseconds(400))
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(10))
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        let first = Task { await manager.reselect() }
        try await Task.sleep(for: .milliseconds(50))
        let clock = ContinuousClock()
        let start = clock.now
        paths.emit(cellular)
        let found = await awaitState(manager) { $0.endpoint != nil }
        XCTAssertEqual(found, .connected(tailnet))
        XCTAssertLessThan(clock.now - start, .milliseconds(250), "straight from one network to another: a round of its own")
        _ = await first.value
        try await Task.sleep(for: .milliseconds(450))
        let state = await manager.current
        XCTAssertEqual(state, .connected(tailnet))
        await manager.stop()
    }

    func testNoNetworkWhereItStartsTriesNothing() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        await manager.startMonitoring(ScriptedPaths(now: none))
        let state = await manager.reselect()
        XCTAssertEqual(state, .waitingForNetwork)
        XCTAssertEqual(prober.probed, [], "as AppModel.connect goes: the network first, then a selection")
        await manager.stop()
    }

    func testTheNetworkGoneWhileDiscoveringProbesNothingAfter() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: SlowDiscovery(.milliseconds(300)), prober: prober)
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        let selecting = Task { await manager.reselect() }
        try await Task.sleep(for: .milliseconds(50))
        paths.emit(none)
        _ = await selecting.value
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(prober.probed, [], "discovery ended with no network: nothing probed")
        await manager.stop()
    }

    func testBehindTheNetworkBackTriesNothingTillARequestAsks() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        await manager.background()
        paths.emit(none)
        paths.emit(wifi)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(prober.probed, [], "behind: nothing by itself")
        let e = try await manager.endpoint()
        XCTAssertEqual(e, lan, "a request asks: then it selects")
        await manager.stop()
    }

    func testStoppedNothingIsProbed() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        _ = try await manager.endpoint()
        let before = prober.probed.count
        await manager.stop()
        _ = await manager.verify()
        _ = await manager.reselect()
        XCTAssertEqual(prober.probed.count, before, "a call from before the stop asks nothing")

        let never = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        await never.stop()
        _ = try? await never.endpoint()
        XCTAssertEqual(prober.probed.count, before)
    }

    // MARK: - review #2557, #2558

    func testARequestBeforeTheFirstReadingWaitsForIt() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        // As AppModel makes it: the API out at once, the network said 180 ms later.
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober,
                                        paths: ScriptedPaths(now: none, after: .milliseconds(180)))
        try await Task.sleep(for: .milliseconds(30))
        do { _ = try await manager.endpoint(); XCTFail("no network") } catch { XCTAssertEqual(error as? APIError, .offline) }
        XCTAssertEqual(prober.probed, [], "waited for the reading, then tried nothing")
        let state = await manager.current
        XCTAssertEqual(state, .waitingForNetwork)
        await manager.stop()
    }

    func testAFrontCheckOverTakenByANetworkChangeUndoesNothing() async throws {
        for checkAnswers in [false, true] {
            // The /healthz of the check comes back late (failing or not); a selection's probes answer at once.
            let prober = CheckingProber(check: checkAnswers ? .ok : .unreachable("old network"), after: .milliseconds(200))
            let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(10))
            let first = try await manager.lease()
            await manager.reportAnswer(first, seconds: 0.01)
            let paths = ScriptedPaths()
            await manager.startMonitoring(paths)
            paths.emit(wifi)
            let seen = Seen(await manager.states())
            let check = Task { await manager.verify() }
            try await Task.sleep(for: .milliseconds(30))
            paths.emit(cellular)
            try await Task.sleep(for: .milliseconds(60))
            let now = try await manager.lease()
            await manager.reportAnswer(now, seconds: 0.01)   // the new network's first answer
            _ = await check.value
            try await seen.until { $0 == [.connected(lan)] }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(seen.states, [.connected(lan)], "the old check \(checkAnswers ? "answered" : "failed"): nothing undone")
            let status = await manager.status
            XCTAssertFalse(status.updating, "the answer had on the new network stands")
            await manager.stop()
        }
    }

    func testStoppedTheOldAPIAsksNothingAndACheckOnItsWayEnds() async throws {
        let prober = CheckingProber(check: .unreachable("gone"), after: .milliseconds(100))
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        _ = try await manager.endpoint()
        let check = Task { await manager.verify() }
        try await Task.sleep(for: .milliseconds(20))
        await manager.stop()
        do { _ = try await manager.endpoint(); XCTFail("stopped: not the address it had") } catch {}
        _ = await check.value
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(prober.checks, 1, "the /healthz on its way, no second one")
    }

    func testARequestFromBeforeTheNetworkWentIsNotThisConnections() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(10))
        let slow = LockedBox(true)
        let transport = FakeTransport { req, _ in
            if slow.value {
                await uncancelledSleep(.milliseconds(240))
                return (Data(#"{"terminals":[],"agents":[]}"#.utf8), httpResponse(req.url))
            }
            return (Data(#"{"terminals":[],"agents":[]}"#.utf8), httpResponse(req.url))
        }
        var built = AgentSwitchAPI(endpoints: manager, transport: transport, token: "t")
        built.coalescer = ReadCoalescer()
        let api = built
        _ = try await manager.endpoint()
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        let old = Task { try await api.terminals() }   // on its way when the network goes
        try await Task.sleep(for: .milliseconds(30))
        paths.emit(none)
        paths.emit(wifi)
        _ = await awaitState(manager) { $0.endpoint != nil }
        _ = try await old.value
        let status = await manager.status
        XCTAssertTrue(status.updating, "an answer on the connection before is not this one's first")
        await manager.stop()
    }

    func testTheSameReadIsNotSharedAcrossConnections() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(10))
        let slow = LockedBox(true)
        let transport = FakeTransport { req, _ in
            if slow.value { await uncancelledSleep(.milliseconds(300)) }
            return (Data(#"{"terminals":[],"agents":[]}"#.utf8), httpResponse(req.url))
        }
        var built = AgentSwitchAPI(endpoints: manager, transport: transport, token: "t")
        built.coalescer = ReadCoalescer()
        let api = built
        _ = try await manager.endpoint()
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        let old = Task { try await api.terminals() }
        try await Task.sleep(for: .milliseconds(30))
        paths.emit(none)
        paths.emit(wifi)
        _ = await awaitState(manager) { $0.endpoint != nil }
        slow.withLock { $0 = false }
        _ = try await api.terminals()   // the old one still on its way
        let status = await manager.status
        XCTAssertFalse(status.updating, "its own request, answered on this connection")
        XCTAssertEqual(transport.paths.filter { $0 == "/terminals" }.count, 2)
        _ = try await old.value
        await manager.stop()
    }

    func testFailuresFromBeforeTheNetworkWentDoNotGiveTheAddressUp() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(10))
        let oldNetwork = LockedBox(true)
        let transport = FakeTransport { req, _ in
            if oldNetwork.value {
                await uncancelledSleep(.milliseconds(280))
                throw APIError.transport("the network went")
            }
            return (Data(#"{"terminals":[],"agents":[]}"#.utf8), httpResponse(req.url))
        }
        let api = AgentSwitchAPI(endpoints: manager, transport: transport, token: "t")
        _ = try await manager.endpoint()
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        let old = (0..<3).map { _ in Task { try? await api.terminals() } }
        try await Task.sleep(for: .milliseconds(30))
        paths.emit(none)
        paths.emit(wifi)
        _ = await awaitState(manager) { $0.endpoint != nil }
        oldNetwork.withLock { $0 = false }
        _ = try await api.terminals()
        let seen = Seen(await manager.states())
        for task in old { _ = await task.value }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(seen.states, [.connected(lan)], "three failures of the connection before: not this one's")
        await manager.stop()
    }

    /// Review #2638 ①: Wi-Fi straight to cellular, nothing between, the same address chosen again: still another
    /// connection — what was asked on the one before neither counts against it nor is shared with it.
    func testStraightToAnotherNetworkTheSameAddressIsAnotherConnection() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober, settleDelay: .milliseconds(10))
        let oldNetwork = LockedBox(true)
        let transport = FakeTransport { req, _ in
            if oldNetwork.value {
                await uncancelledSleep(.milliseconds(280))
                throw APIError.transport("the network went")
            }
            return (Data(#"{"terminals":[],"agents":[]}"#.utf8), httpResponse(req.url))
        }
        var built = AgentSwitchAPI(endpoints: manager, transport: transport, token: "t")
        built.coalescer = ReadCoalescer()
        let api = built
        let before = try await manager.lease()
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        let old = (0..<3).map { _ in Task { try? await api.terminals() } }
        try await Task.sleep(for: .milliseconds(30))
        paths.emit(cellular)
        try await Task.sleep(for: .milliseconds(60))   // the quiet selection over: the same address
        let now = try await manager.lease()
        XCTAssertEqual(now.endpoint, before.endpoint)
        XCTAssertNotEqual(now.connection, before.connection)
        oldNetwork.withLock { $0 = false }
        _ = try await api.terminals()   // its own, not the three on their way
        let seen = Seen(await manager.states())
        // Asked of the manager itself, too (review #2700: a plain method lost to the protocol's async default).
        for _ in 0..<3 { await manager.reportFailure(before) }
        for task in old { _ = await task.value }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(seen.states, [.connected(lan)], "three failures of the network before: not this one's")
        await manager.stop()
    }

    /// Review #2638 ②: a front check on its way is over when the app goes behind: no second /healthz, no selection.
    func testBehindTheFrontCheckOnItsWayAsksNoMore() async throws {
        let prober = CheckingProber(check: .unreachable("asleep"), after: .milliseconds(100))
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        _ = try await manager.endpoint()
        let seen = Seen(await manager.states())
        let check = Task { await manager.verify() }
        try await Task.sleep(for: .milliseconds(20))
        await manager.background()
        _ = await check.value
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(prober.checks, 1, "the /healthz on its way, no second one")
        XCTAssertEqual(seen.states, [.connected(lan)], "nothing given up, nothing selected behind")
        await manager.stop()
    }

    /// Review #2638 ②: in front again, the check begun before is over too — its late answer does not show Updating
    /// over the answer a request had since.
    func testAnotherFrontCheckEndsTheOneBefore() async throws {
        let prober = DelayedChecks([.milliseconds(300), .milliseconds(10)])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        let first = try await manager.lease()
        await manager.reportAnswer(first, seconds: 0.01)
        let old = Task { await manager.verify() }
        try await Task.sleep(for: .milliseconds(20))
        await manager.background()
        try await Task.sleep(for: .milliseconds(10))
        _ = await manager.verify()
        let now = try await manager.lease()
        await manager.reportAnswer(now, seconds: 0.01)   // a page's answer since
        _ = await old.value
        let status = await manager.status
        XCTAssertFalse(status.updating, "the check before, answered late, changes nothing")
        XCTAssertEqual(prober.checks, 2)
        await manager.stop()
    }

    // MARK: - in front, behind

    func testInFrontAgainTheCountStartsAgainAndBehindNothingWaits() async throws {
        let waits = Waits()
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: FakeProber([:]), random: { 0.5 }, wait: waits.hold)
        _ = try? await manager.endpoint()
        try await waits.until(1)
        await manager.reselect()
        try await waits.until(2)
        await manager.reselect()
        try await waits.until(3)
        XCTAssertEqual(waits.asked, [1, 1, 2].map { Duration.seconds($0) })
        await manager.background()
        await manager.reselect()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(waits.asked.count, 3, "behind: no timed retry")
        await manager.verify()
        try await waits.until(4)
        XCTAssertEqual(waits.asked.last, .seconds(1), "in front: tried at once, the count from one again")
        await manager.stop()
    }

    func testANetworkChangeStartsTheCountAgain() async throws {
        let waits = Waits()
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: FakeProber([:]), settleDelay: .milliseconds(10),
                                        random: { 0.5 }, wait: waits.hold)
        let paths = ScriptedPaths()
        await manager.startMonitoring(paths)
        paths.emit(wifi)
        _ = try? await manager.endpoint()
        try await waits.until(1)
        await manager.reselect()
        try await waits.until(2)
        await manager.reselect()
        try await waits.until(3)
        XCTAssertEqual(waits.asked, [1, 1, 2].map { Duration.seconds($0) })
        paths.emit(cellular)
        try await waits.until(4)
        XCTAssertEqual(waits.asked.last, .seconds(1), "tried at once, the count from one again")
        await manager.stop()
    }

    // MARK: - Updating

    func testUpdatingFromAnAddressChosenTillItsFirstAnswer() async throws {
        let prober = FakeProber(["192.168.1.5": .ok])
        let manager = ConnectionManager(book: book, token: "t", discovery: nil, prober: prober)
        let e = try await manager.endpoint()
        var status = await manager.status
        XCTAssertTrue(status.updating, "just chosen: the pages have nothing from it yet")
        XCTAssertEqual(ConnectionProgress().phase(status), .updating(lan))
        await manager.reportAnswer(e, seconds: 0.05)
        status = await manager.status
        XCTAssertFalse(status.updating, "the first answer")
        XCTAssertEqual(ConnectionProgress().phase(status), .connected(lan))

        await manager.verify()
        status = await manager.status
        XCTAssertTrue(status.updating, "in front again, the address confirmed: what the pages show is from before")
        await manager.reportAnswer(e, seconds: 0.05)
        status = await manager.status
        XCTAssertFalse(status.updating)
        await manager.stop()
    }

    // MARK: - the line

    func testTheLineSaysFourThingsAndNoneWhenNormal() {
        let since = Date(timeIntervalSince1970: 0)
        let progress = ConnectionProgress()
        XCTAssertEqual(progress.phase(.waitingForNetwork), .waitingForNetwork)
        XCTAssertEqual(progress.phase(.idle), .connecting)
        XCTAssertEqual(progress.phase(.selecting), .connecting)
        XCTAssertEqual(progress.phase(.unreachable), .connecting, "every try again in a row: Connecting, no count")
        XCTAssertEqual(progress.phase(.connected(lan), updating: true), .updating(lan))
        XCTAssertEqual(progress.phase(.connected(lan), slow: true, updating: true), .updating(lan))
        XCTAssertEqual(progress.phase(.connected(lan), slow: true), .slow(lan))
        XCTAssertEqual([ConnectionPhase.waitingForNetwork, .connecting, .updating(lan), .lost, .unpaired].map(\.text),
                       ["Waiting for Network", "Connecting", "Updating", "Mac Not Found", "Unpaired"])
        XCTAssertEqual(ConnectionPhase.slow(lan).text, "Slow · LAN", "for Settings › Mac")
        var line = ConnectionLine()
        line.saw(.slow(lan), at: since)
        XCTAssertNil(line.shown(.slow(lan), at: since.addingTimeInterval(5)), "Slow is not on the line (lead #2498)")
        XCTAssertTrue(ConnectionPhase.lost.canRetry)
        XCTAssertFalse(ConnectionPhase.connecting.canRetry)

        let failing = progress.after(.unreachable, at: since)
        XCTAssertEqual(failing.phase(.selecting, now: since.addingTimeInterval(ConnectionProgress.lostAfter - 1)), .connecting)
        XCTAssertEqual(failing.phase(.unreachable, now: since.addingTimeInterval(ConnectionProgress.lostAfter)), .lost)
        XCTAssertNil(failing.after(.waitingForNetwork).failingSince, "minutes without a network say nothing of the Mac")
        XCTAssertNil(failing.after(.connected(lan)).failingSince)
    }

    func testTheLineWaitsASecondFromLeavingNormalAndGoesAtOnce() {
        let t = Date(timeIntervalSince1970: 0)
        var line = ConnectionLine()
        line.saw(.connected(lan), at: t)
        XCTAssertNil(line.troubleSince)
        line.saw(.connecting, at: t)
        XCTAssertNil(line.shown(.connecting, at: t.addingTimeInterval(0.9)), "a blip never shows")
        XCTAssertEqual(line.due(.connecting), t.addingTimeInterval(1))
        line.saw(.updating(lan), at: t.addingTimeInterval(0.6))
        XCTAssertEqual(line.shown(.updating(lan), at: t.addingTimeInterval(1)), .updating(lan),
                       "counted from leaving normal, not again from Connecting to Updating")
        line.saw(.waitingForNetwork, at: t.addingTimeInterval(3))
        XCTAssertEqual(line.shown(.waitingForNetwork, at: t.addingTimeInterval(3)), .waitingForNetwork)
        line.saw(.connected(lan), at: t.addingTimeInterval(4))
        XCTAssertNil(line.shown(.connected(lan), at: t.addingTimeInterval(4)), "back to normal: gone at once")
        XCTAssertNil(line.troubleSince)

        line.saw(.waitingForNetwork, at: t.addingTimeInterval(10))
        XCTAssertNil(line.shown(.waitingForNetwork, at: t.addingTimeInterval(10.5)), "the second again after normal")
        XCTAssertEqual(line.shown(.waitingForNetwork, at: t.addingTimeInterval(11)), .waitingForNetwork)

        var now = ConnectionLine()
        for phase in [ConnectionPhase.lost, .unpaired, .certificateChanged] {
            now.saw(phase, at: t)
            XCTAssertEqual(now.shown(phase, at: t), phase, "the user's to act on: at once")
            XCTAssertNil(now.due(phase))
        }
    }
}

// MARK: - helpers

/// The first state that matches, within `limit`; nil if none came.
func awaitState(_ manager: ConnectionManager, within limit: Duration = .seconds(3),
                _ matches: @escaping @Sendable (ConnectionState) -> Bool) async -> ConnectionState? {
    await withTaskGroup(of: ConnectionState?.self) { group in
        group.addTask {
            for await state in await manager.states() where matches(state) { return state }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: limit)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

/// Every state of a stream from `states()`: the one it starts with, and each one after.
final class Seen: @unchecked Sendable {
    private let box = LockedBox<[ConnectionState]>([])
    private var task: Task<Void, Never>?
    var states: [ConnectionState] { box.value }

    init(_ stream: AsyncStream<ConnectionState>) {
        let box = self.box
        task = Task { for await state in stream { box.withLock { $0.append(state) } } }
    }

    /// Till the states seen so far match, or `limit` passes.
    func until(within limit: Duration = .seconds(3), _ matches: ([ConnectionState]) -> Bool) async throws {
        let clock = ContinuousClock()
        let end = clock.now + limit
        while !matches(states) {
            guard clock.now < end else { throw TimedOut(description: "seen \(states)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    deinit { task?.cancel() }
}

struct TimedOut: Error, CustomStringConvertible {
    let description: String
}

/// The waits a manager asks for between tries.
final class Waits: @unchecked Sendable {
    private let box = LockedBox<[Duration]>([])
    var asked: [Duration] { box.value }

    /// Each wait noted and over at once: the tries come one after another.
    var pass: @Sendable (Duration) async -> Void {
        let box = self.box
        return { wait in
            box.withLock { $0.append(wait) }
            await Task.yield()
        }
    }

    /// Each wait noted and held (till cancelled): the next try comes only when the test says.
    var hold: @Sendable (Duration) async -> Void {
        let box = self.box
        return { wait in
            box.withLock { $0.append(wait) }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    func until(_ count: Int, within limit: Duration = .seconds(3)) async throws {
        let clock = ContinuousClock()
        let end = clock.now + limit
        while asked.count < count {
            guard clock.now < end else { throw TimedOut(description: "only \(asked.count) of \(count) waits asked") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// The first probe of `lateHost` answers OK only after `after`, cancelled or not (a reply on its way when the network
/// went); every later one of it fails, every other host answers.
final class LateFirstProber: EndpointProber, @unchecked Sendable {
    let lateHost: String
    let after: Duration
    private let calls = LockedBox<[String]>([])

    init(lateHost: String, after: Duration) {
        self.lateHost = lateHost
        self.after = after
    }

    var probed: [String] { calls.value }

    func probe(_ endpoint: APIEndpoint, token: String?) async -> ProbeOutcome {
        let n = calls.withLock { all -> Int in
            all.append(endpoint.host)
            return all.filter { $0 == endpoint.host }.count
        }
        guard endpoint.host == lateHost else { return endpoint.host == "100.101.102.103" ? .ok : .unreachable("no route") }
        guard n == 1 else { return .unreachable("this network has no LAN") }
        await uncancelledSleep(after)
        return .ok
    }
}

/// A selection's probes (with the token) answer at once; a front check's `/healthz` (without) says `check` after
/// `after`, cancelled or not.
final class CheckingProber: EndpointProber, @unchecked Sendable {
    let check: ProbeOutcome
    let after: Duration
    private let count = LockedBox(0)

    init(check: ProbeOutcome, after: Duration) {
        self.check = check
        self.after = after
    }

    var checks: Int { count.value }

    func probe(_ endpoint: APIEndpoint, token: String?) async -> ProbeOutcome {
        guard token == nil else { return endpoint.host == "192.168.1.5" ? .ok : .unreachable("no route") }
        count.withLock { $0 += 1 }
        await uncancelledSleep(after)
        return check
    }
}

/// Front checks (`/healthz` without a token) answered OK, each after its own wait; a selection's probes at once.
final class DelayedChecks: EndpointProber, @unchecked Sendable {
    private let waits: [Duration]
    private let count = LockedBox(0)

    init(_ waits: [Duration]) { self.waits = waits }

    var checks: Int { count.value }

    func probe(_ endpoint: APIEndpoint, token: String?) async -> ProbeOutcome {
        guard token == nil else { return .ok }
        let n = count.withLock { $0 += 1; return $0 - 1 }
        await uncancelledSleep(n < waits.count ? waits[n] : .zero)
        return .ok
    }
}

/// Looks for `took`, whatever happens meanwhile.
struct SlowDiscovery: ServiceDiscovery {
    let took: Duration
    init(_ took: Duration) { self.took = took }
    func discover(timeout: Duration) async -> [DiscoveredService] {
        await uncancelledSleep(took)
        return []
    }
}

func uncancelledSleep(_ d: Duration) async {
    let ms = Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(ms)) { cont.resume() }
    }
}

/// Each host's answers in turn, the last one for good.
final class SequencedProber: EndpointProber, @unchecked Sendable {
    private let script: LockedBox<[String: [ProbeOutcome]]>
    private let calls = LockedBox<[String]>([])

    init(_ script: [String: [ProbeOutcome]]) { self.script = LockedBox(script) }

    var probed: [String] { calls.value }

    func then(_ host: String, _ outcomes: [ProbeOutcome]) { script.withLock { $0[host] = outcomes } }

    func probe(_ endpoint: APIEndpoint, token: String?) async -> ProbeOutcome {
        calls.withLock { $0.append(endpoint.host) }
        return script.withLock { all -> ProbeOutcome in
            guard var queue = all[endpoint.host], let first = queue.first else { return .unreachable("no route") }
            if queue.count > 1 { queue.removeFirst() }
            all[endpoint.host] = queue
            return first
        }
    }
}
