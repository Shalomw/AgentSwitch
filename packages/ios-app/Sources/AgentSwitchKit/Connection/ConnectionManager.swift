import Foundation

/// A network path as far as re-selection cares: when this changes, the best address may have changed too.
public struct NetworkPathSnapshot: Sendable, Hashable {
    public let satisfied: Bool
    public let interfaces: [String]   // "wifi:en0", "cellular:pdp_ip0", "other:utun4"…

    public init(satisfied: Bool, interfaces: [String]) {
        self.satisfied = satisfied
        self.interfaces = interfaces
    }
}

/// Network path changes (NWPathMonitor in the app, a scripted stream in tests).
public protocol PathMonitoring: Sendable {
    func changes() -> AsyncStream<NetworkPathSnapshot>
    /// The path as it is now, before anything is selected; nil where it cannot say at once.
    func current() async -> NetworkPathSnapshot?
}

extension PathMonitoring {
    public func current() async -> NetworkPathSnapshot? { nil }
}

public enum ConnectionState: Sendable, Equatable {
    case idle
    case selecting
    case connected(APIEndpoint)
    /// The Mac rejected the device token: pair again.
    case unauthorized
    /// Something answered with a different certificate.
    case pinMismatch(seen: String?)
    case unreachable
    /// The phone itself has no network (NWPathMonitor): nothing is tried until it is back (lead #2490, plan 3).
    case waitingForNetwork

    public var endpoint: APIEndpoint? {
        if case .connected(let e) = self { return e }
        return nil
    }
}

/// What the connection line is made of, all of it from one moment: the state, and how the address in use fares —
/// slow (LinkHealth), or not answered yet since it was chosen, confirmed or got back (the line's Updating). One stream
/// for all three, so the line never sees a state without its own `updating` (a moment of normal in between would start
/// its second again).
public struct ConnectionStatus: Sendable, Equatable {
    public let state: ConnectionState
    public let slow: Bool
    public let updating: Bool

    public init(state: ConnectionState, slow: Bool = false, updating: Bool = false) {
        self.state = state
        self.slow = slow
        self.updating = updating
    }
}

/// Owns "which address do we use now" for one paired Mac. Selection runs on first use, after the address in use is
/// given up, and when the network comes back or changes; concurrent callers share one selection. When no address
/// answers it tries again by itself on `RetrySchedule` and never gives up (control-v0 §5: a Mac that sleeps for an hour
/// must be found again without the user doing anything); meanwhile callers fail at once instead of each starting a
/// selection of their own. Lead #2490 (plan 2, 3; the same on Android):
/// - No network: nothing is tried and callers fail at once; the address in use is kept for when it is back.
/// - The network back or changed: the count starts again. With an address in use it stays in use while another
///   selection runs quietly behind it, and is left only for another one chosen, or when it does not answer two
///   `/healthz` either; with none, a selection at once.
/// - In front again (`verify`): the count starts again; behind (`background`) nothing is tried by itself — no timed
///   retries, no selection when the network comes back — only for a request that asks (review #2536).
/// A selection runs in rounds: the network going or changing ends the round under way, and what a round ended so
/// finds is let go (`generation`; review #2532) — it was looking on a network that is not the one now.
public actor ConnectionManager: EndpointProviding {
    private var book: any ServerAddressBook
    private let token: String?
    private let discovery: (any ServiceDiscovery)?
    private let prober: any EndpointProber
    private let discoveryTimeout: Duration
    private let settleDelay: Duration
    private let retry: RetrySchedule
    private let random: @Sendable () -> Double
    private let wait: @Sendable (Duration) async -> Void

    private var state: ConnectionState = .idle
    /// The selection under way, by its round.
    private var inflight: (round: Int, task: Task<ConnectionState, Never>)?
    /// The current round: a selection's outcome counts only while it is still the one.
    private var generation = 0
    /// Front checks (`verify`) begun, and the app gone behind: a check sees by it whether it is still the one asked.
    private var checks = 0
    private var monitor: Task<Void, Never>?
    /// A change between two networks, waiting out `settleDelay`; `settleToken` says which one may still act.
    private var settling: Task<Void, Never>?
    private var settleToken = 0
    /// Each connection made, counted: a request's outcome is told with the one it was made on (`EndpointLease`).
    private var connection = 0
    /// The network as it is first, on its way (`paths` given at init, or `startMonitoring`): everything that would
    /// probe waits for it, so a phone with no network probes nothing (review #2536, #2557).
    private var firstReading: Task<NetworkPathSnapshot?, Never>?
    private var paths: (any PathMonitoring)?
    /// The next automatic selection while unreachable; `failures` drives its delay.
    private var retryTask: Task<Void, Never>?
    private var failures = 0
    /// After `stop()` nothing starts again (a selection that was running when it stopped schedules no retry).
    private var stopped = false
    /// The phone has a network, as NWPathMonitor last said; taken to have one until it says otherwise.
    public private(set) var online = true
    /// The app is behind: no timed retries until it is in front again (`verify`).
    private var behind = false
    /// The address in use when the network went, used again when it is back.
    private var kept: APIEndpoint?
    /// Connected, and nothing asked since the address was chosen, confirmed in front again or got back with the
    /// network has been answered: the pages still show what they had before (the line's Updating).
    private var unanswered = false
    private var observers: [UUID: AsyncStream<ConnectionState>.Continuation] = [:]
    /// How the address in use fares (LinkHealth): its answers' times, the failures since the last answer.
    public private(set) var health = LinkHealth()
    private var statusObservers: [UUID: AsyncStream<ConnectionStatus>.Continuation] = [:]
    private var told: ConnectionStatus?
    /// The last selection: when it ended and how each address fared (settings › Mac shows it).
    public private(set) var lastReport: (at: Date, reports: [ProbeReport])?

    /// `paths`: the network followed from the start (NWPathMonitor in the app). `random` draws each wait's share of
    /// `retry.jitter`; `wait` sleeps (a test's own, to see the waits asked for).
    public init(book: any ServerAddressBook, token: String?, discovery: (any ServiceDiscovery)?, prober: any EndpointProber,
                paths: (any PathMonitoring)? = nil,
                discoveryTimeout: Duration = .milliseconds(1500), settleDelay: Duration = .milliseconds(500),
                retry: RetrySchedule = .standard, random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) },
                wait: (@Sendable (Duration) async -> Void)? = nil) {
        self.paths = paths
        self.firstReading = paths.map { p in Task { await p.current() } }
        self.book = book
        self.token = token
        self.discovery = discovery
        self.prober = prober
        self.discoveryTimeout = discoveryTimeout
        self.settleDelay = settleDelay
        self.retry = retry
        self.random = random
        self.wait = wait ?? Self.pause
    }

    /// The retry's own wait, a function and not a closure written as `wait`'s default: built by Xcode 26.6 (Swift 6.3.3)
    /// and run on macOS 26, a retry awaiting that default closure aborted with "freed pointer was not the last
    /// allocation", stopped or not, while the same closure handed in from outside ran (ci-probe-ios, lead #3042).
    private static func pause(_ delay: Duration) async {
        try? await Task.sleep(for: delay)
    }

    public var current: ConnectionState { state }

    /// State changes, starting with the current one.
    public func states() -> AsyncStream<ConnectionState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ConnectionState>.makeStream(bufferingPolicy: .bufferingNewest(8))
        continuation.yield(state)
        observers[id] = continuation
        continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        return stream
    }

    /// The state with how the address fares, starting with now, each time any of it changes.
    public func statuses() -> AsyncStream<ConnectionStatus> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ConnectionStatus>.makeStream(bufferingPolicy: .bufferingNewest(8))
        continuation.yield(status)
        statusObservers[id] = continuation
        continuation.onTermination = { _ in Task { await self.removeStatusObserver(id) } }
        return stream
    }

    public var status: ConnectionStatus {
        let connected = state.endpoint != nil
        return ConnectionStatus(state: state, slow: connected && health.slow, updating: connected && unanswered)
    }

    public func endpoint() async throws -> APIEndpoint {
        // Stopped (another Mac now): the old API asks nothing more of this one (review #2557).
        if stopped { throw APIError.unreachable }
        await readFirst()
        if let endpoint = state.endpoint { return endpoint }
        // No network: nothing to try until it is back.
        if state == .waitingForNetwork { throw APIError.offline }
        // The automatic retry owns the next attempt; a poll or a stream asking now would only pile selections up.
        if state == .unreachable, retryTask != nil { throw APIError.unreachable }
        switch await reselect() {
        case .connected(let endpoint): return endpoint
        case .unauthorized: throw APIError.unauthorized
        case .pinMismatch(let seen): throw APIError.pinMismatch(seen: seen)
        case .waitingForNetwork: throw APIError.offline
        case .idle, .selecting, .unreachable: throw APIError.unreachable
        }
    }

    public func lease() async throws -> EndpointLease {
        let endpoint = try await self.endpoint()
        return EndpointLease(endpoint: endpoint, connection: connection)
    }

    /// A request made on a connection before this one — the network gone and back to the same address — says nothing
    /// of this one (review #2558). Async as the protocol's: asked of the manager itself with `await`, a plain one lost
    /// to the protocol's own async default, which does not look at the connection (review #2700).
    public func reportFailure(_ lease: EndpointLease) async {
        guard lease.connection == connection else { return }
        await reportFailure(lease.endpoint)
    }

    public func reportAnswer(_ lease: EndpointLease, seconds: TimeInterval) async {
        guard lease.connection == connection else { return }
        await reportAnswer(lease.endpoint, seconds: seconds)
    }

    private func record(_ reports: [ProbeReport]) {
        lastReport = (Date(), reports)
    }

    /// New addresses for the same Mac (it told us where it is now); the next selection uses them.
    public func update(book: any ServerAddressBook) {
        self.book = book
    }

    /// A request to `endpoint` got no answer. The address is kept — the next request tries it again — until
    /// LinkHealth gives it up (three in a row, or 45 s of them); meanwhile it is Slow (settings › Mac).
    public func reportFailure(_ endpoint: APIEndpoint) async {
        guard state.endpoint == endpoint else { return }
        let drop = health.failed()
        if drop {
            health = LinkHealth()
            set(.idle)
            // Nobody may ask again soon (the user on Settings): it looks for another one by itself, at once, then on
            // the retry pace (review #2532). Behind, the next request does.
            if !behind { Task { await self.selectIfIdle() } }
        }
        publish()
    }

    private func selectIfIdle() async {
        guard state == .idle else { return }
        await reselect()
    }

    public func reportAnswer(_ endpoint: APIEndpoint, seconds: TimeInterval) async {
        guard state.endpoint == endpoint else { return }
        health.answered(in: seconds)
        unanswered = false
        publish()
    }

    public func timeout(_ base: TimeInterval) async -> TimeInterval { health.timeout(base) }

    /// Runs a selection (or joins the one in progress).
    @discardableResult
    public func reselect() async -> ConnectionState {
        await select(quietly: false)
    }

    /// One selection, or the one in progress joined. `quietly`, with an address in use: that address stays in use
    /// meanwhile, and after it too unless another one is chosen or it does not answer two `/healthz` either (plan 2:
    /// a network change leaves what works alone till something better is found). With no network, stopped, nothing.
    private func select(quietly: Bool) async -> ConnectionState {
        await readFirst()
        guard online, !stopped else { return state }
        if let inflight { return await inflight.task.value }
        let keep = quietly ? state.endpoint : nil
        if keep == nil { set(.selecting) }
        generation += 1
        let round = generation
        let (book, token, discovery, prober, timeout) = (self.book, self.token, self.discovery, self.prober, self.discoveryTimeout)
        let task = Task<ConnectionState, Never> {
            let found = await discovery?.discover(timeout: timeout) ?? []
            // The network gone while it looked, or another round begun: nothing probed (review #2536).
            guard !Task.isCancelled, await self.isCurrent(round) else { return await self.current }
            let candidates = EndpointSelector.candidates(for: book, discovered: found)
            let (selection, reports) = await EndpointSelector.selectReporting(from: candidates, token: token, prober: prober)
            let result: ConnectionState
            switch selection {
            case .selected(let endpoint): result = .connected(endpoint)
            case .unauthorized: result = .unauthorized
            case .pinMismatch(let seen): result = .pinMismatch(seen: seen)
            case .unreachable: result = .unreachable
            }
            return await self.finish(round, result, reports: reports, keep: keep)
        }
        inflight = (round, task)
        return await task.value
    }

    private func isCurrent(_ round: Int) -> Bool { round == generation && online && !stopped }

    /// A round's outcome, taken if the round is still the current one; else the state as it is.
    private func finish(_ round: Int, _ found: ConnectionState, reports: [ProbeReport], keep: APIEndpoint?) async -> ConnectionState {
        guard isCurrent(round) else { return state }
        record(reports)
        var result = found
        var chosen = true
        if let keep, result == .unreachable, state.endpoint == keep, await answers(keep, round: round) {
            result = .connected(keep)
            chosen = false
        }
        guard isCurrent(round) else { return state }
        inflight = nil
        if chosen, let endpoint = result.endpoint, endpoint != state.endpoint || health.strikes > 0 {
            // A probe is two requests (/healthz, /me): half its time is one answer's.
            let probe = lastReport?.reports.first { $0.endpoint == endpoint }?.seconds
            health = LinkHealth(rtt: probe.map { $0 / 2 })
        }
        set(result)
        publish()
        scheduleRetry(after: result)
        return result
    }

    /// The round under way is let go: it was for a network that has gone or changed, or the manager stopped.
    private func supersede() {
        generation += 1
        inflight?.task.cancel()
        inflight = nil
    }

    /// Asked twice before it is given up: one probe lost on a slow path is not a gone Mac. Not again once the round
    /// is over (the network changed, stopped).
    private func answers(_ endpoint: APIEndpoint, round: Int, check: Int? = nil) async -> Bool {
        for _ in 0..<2 where state.endpoint == endpoint && isCurrent(round) && check.map({ $0 == checks }) ?? true {
            if await prober.probe(endpoint, token: nil) == .ok { return true }
        }
        return false
    }

    /// Back in the foreground (control-v0 §5): the address that worked before the phone slept may be gone (another
    /// Wi-Fi, Tailscale switched off) while the state still says connected. A short `/healthz` on it, then Updating
    /// till the pages have an answer; a new selection when it does not answer, or when there was no address to check
    /// (at once: the count starts again). A revoked pairing stays as it is, and with no network nothing is tried.
    @discardableResult
    public func verify() async -> ConnectionState {
        behind = false
        failures = 0
        cancelRetry()
        // Each check its own: one under way is over when the app goes behind or another begins (review #2638).
        checks += 1
        let check = checks
        await readFirst()
        if stopped || !online || state == .unauthorized || check != checks { return state }
        guard let endpoint = state.endpoint else { return await reselect() }
        // The check is of this round: the network changing meanwhile starts another, and what this one finds after
        // is let go — an answer already had on the new one is not undone, nor the address it chose (review #2557).
        let round = generation
        let ok = await answers(endpoint, round: round, check: check)
        guard check == checks, isCurrent(round), state.endpoint == endpoint else { return state }
        if ok {
            unanswered = true
            publish()
            return state
        }
        set(.idle)
        return await reselect()
    }

    /// The app went behind: no timed retries till it is in front again (`verify`). A request made meanwhile still
    /// selects for itself.
    public func background() {
        behind = true
        checks += 1
        cancelRetry()
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
    }

    private func scheduleRetry(after result: ConnectionState) {
        cancelRetry()
        guard result == .unreachable else {
            failures = 0
            return
        }
        failures += 1
        guard !stopped, online, !behind else { return }
        let delay = retry.delay(afterFailures: failures, random: random())
        let wait = self.wait
        retryTask = Task { [weak self] in
            await wait(delay)
            guard !Task.isCancelled else { return }
            await self?.retryNow()
        }
    }

    private func retryNow() async {
        retryTask = nil
        guard state == .unreachable, online, !behind, !stopped else { return }
        await reselect()
    }

    /// Follows the network (NWPathMonitor): gone, back, or another one. Where it starts is read first, so a phone
    /// that has no network tries nothing (review #2536); the first snapshot after is a change only if it differs.
    public func startMonitoring(_ paths: any PathMonitoring) async {
        monitor?.cancel()
        monitor = nil
        self.paths = paths
        firstReading = Task { await paths.current() }
        await readFirst()
    }

    /// The first reading of the network taken in, once, and the network followed from there. Whoever is woken first
    /// does it, the others find it done.
    private func readFirst() async {
        guard let reading = firstReading else { return }
        let start = await reading.value
        guard firstReading == reading, let paths, !stopped else { return }
        firstReading = nil
        if let start, !start.satisfied { networkGone() }
        follow(paths, from: start)
    }

    private func follow(_ paths: any PathMonitoring, from start: NetworkPathSnapshot?) {
        monitor?.cancel()
        monitor = Task { [weak self] in
            var last = start
            for await snapshot in paths.changes() {
                defer { last = snapshot }
                guard let self else { return }
                await self.saw(snapshot, after: last)
            }
        }
    }

    private func saw(_ snapshot: NetworkPathSnapshot, after previous: NetworkPathSnapshot?) {
        if !snapshot.satisfied {
            networkGone()
            return
        }
        guard let previous, previous != snapshot else { return }
        settleToken += 1
        settling?.cancel()
        settling = nil
        if !previous.satisfied {
            networkChanged()
            return
        }
        // Interfaces come and go for a moment while one network hands over to another; the network gone meanwhile
        // ends the wait (review #2531).
        let (token, delay) = (settleToken, settleDelay)
        settling = Task { [weak self] in
            try? await Task.sleep(for: delay)
            await self?.settled(token)
        }
    }

    private func settled(_ token: Int) {
        guard token == settleToken else { return }
        settling = nil
        networkChanged()
    }

    /// No network: nothing is tried, callers fail at once, the round under way is let go; the address in use is kept
    /// for when it is back. A pairing refused, or a certificate, is said as it is: it is the user's to act on,
    /// network or not.
    private func networkGone() {
        settleToken += 1
        settling?.cancel()
        settling = nil
        online = false
        failures = 0
        cancelRetry()
        supersede()
        switch state {
        case .unauthorized, .pinMismatch, .waitingForNetwork: return
        case .connected(let endpoint): kept = endpoint
        case .idle, .selecting, .unreachable: break
        }
        set(.waitingForNetwork)
        publish()
    }

    /// The network is back, or another one: the count starts again, a round begun on the one before is let go, and
    /// a selection runs at once — quietly behind the address in use, or the one kept from before the network went.
    /// Behind, nothing is asked of the Mac by itself: the next request selects, or `verify` in front (review #2536).
    private func networkChanged() {
        online = true
        failures = 0
        cancelRetry()
        guard !stopped else { return }
        supersede()
        // Another network is another connection, the address the same or not (review #2638: Wi-Fi straight to
        // cellular): what was asked on the one before neither counts against this one nor is shared with it.
        connection += 1
        if state == .waitingForNetwork {
            if let kept {
                set(.connected(kept))
                publish()
            } else {
                set(.idle)
            }
        }
        kept = nil
        if state == .selecting { set(.idle) }
        guard !behind else { return }
        switch state {
        case .connected: Task { await self.select(quietly: true) }
        case .unauthorized, .pinMismatch, .idle, .selecting, .unreachable, .waitingForNetwork: Task { await self.reselect() }
        }
    }

    public func stop() {
        stopped = true
        firstReading?.cancel()
        firstReading = nil
        monitor?.cancel()
        monitor = nil
        settling?.cancel()
        settling = nil
        cancelRetry()
        supersede()
        for continuation in observers.values { continuation.finish() }
        observers.removeAll()
        for continuation in statusObservers.values { continuation.finish() }
        statusObservers.removeAll()
    }

    /// A new address in use has nothing answered yet; no address, nothing to answer.
    private func set(_ new: ConnectionState) {
        guard new != state else { return }
        let before = state.endpoint
        state = new
        if let endpoint = new.endpoint, endpoint != before {
            connection += 1
            unanswered = true
        }
        if new.endpoint == nil { unanswered = false }
        for continuation in observers.values { continuation.yield(new) }
        publish()
    }

    private func publish() {
        let now = status
        guard now != told else { return }
        told = now
        for continuation in statusObservers.values { continuation.yield(now) }
    }

    private func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    private func removeStatusObserver(_ id: UUID) {
        statusObservers.removeValue(forKey: id)
    }
}
