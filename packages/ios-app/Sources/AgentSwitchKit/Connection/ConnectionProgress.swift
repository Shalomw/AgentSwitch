import Foundation

/// What the connection line says (lead #2490, plan 1; the same words on Android, #2499): Waiting for Network when the
/// phone itself has none, Connecting while no address answers, Updating once one does and the pages have no answer of
/// it yet; Mac Not Found after minutes of it, and what the user has to act on (Unpaired, a certificate changed). Normal
/// says nothing, Slow included: how fast the Mac answers is for Settings › Mac (lead #2498).
public enum ConnectionPhase: Sendable, Equatable {
    case connected(APIEndpoint)
    /// Connected, but answers come late or one was lost (LinkHealth): the same address is kept.
    case slow(APIEndpoint)
    /// Connected; nothing asked since the address was chosen, confirmed or got back has been answered yet.
    case updating(APIEndpoint)
    /// The phone has no network: nothing is tried till it is back.
    case waitingForNetwork
    /// No address answers yet (the first connection, the way back, and every try again in a row).
    case connecting
    /// Failing for `ConnectionProgress.lostAfter` or longer.
    case lost
    /// The Mac refused the device token: pair again.
    case unpaired
    case certificateChanged

    public var text: String {
        switch self {
        case .connected(let endpoint): return "Connected · \(endpoint.kind.lineTitle)"
        case .slow(let endpoint): return "Slow · \(endpoint.kind.lineTitle)"
        case .updating: return "Updating"
        case .waitingForNetwork: return "Waiting for Network"
        case .connecting: return "Connecting"
        case .lost: return "Mac Not Found"
        case .unpaired: return "Unpaired"
        case .certificateChanged: return "Certificate Changed · Refused"
        }
    }

    /// Nothing to say on the line.
    public var isNormal: Bool {
        switch self {
        case .connected, .slow: return true
        default: return false
        }
    }

    /// Goes by itself: said only once the trouble has lasted `ConnectionLine.grace`.
    public var isTransient: Bool {
        switch self {
        case .updating, .waitingForNetwork, .connecting: return true
        default: return false
        }
    }

    /// A Retry makes sense (the phone keeps trying anyway).
    public var canRetry: Bool { self == .lost }
}

/// The history the phase needs, updated on every state change (a new copy each time).
public struct ConnectionProgress: Sendable, Equatable {
    /// About six minutes of failures: long enough that the Mac is off, asleep or out of reach, not a network blip.
    public static let lostAfter: TimeInterval = 6 * 60

    /// When selections began to fail, since the last connection. The network gone starts it again: those minutes
    /// say nothing of the Mac.
    public let failingSince: Date?

    public init(failingSince: Date? = nil) {
        self.failingSince = failingSince
    }

    public func after(_ state: ConnectionState, at now: Date = Date()) -> ConnectionProgress {
        switch state {
        case .connected, .waitingForNetwork:
            return ConnectionProgress()
        case .unreachable:
            return ConnectionProgress(failingSince: failingSince ?? now)
        case .idle, .selecting, .unauthorized, .pinMismatch:
            return self
        }
    }

    public func phase(_ state: ConnectionState, slow: Bool = false, updating: Bool = false, now: Date = Date()) -> ConnectionPhase {
        switch state {
        case .connected(let endpoint): return updating ? .updating(endpoint) : slow ? .slow(endpoint) : .connected(endpoint)
        case .unauthorized: return .unpaired
        case .pinMismatch: return .certificateChanged
        case .waitingForNetwork: return .waitingForNetwork
        case .idle, .selecting, .unreachable:
            if let since = failingSince, now.timeIntervalSince(since) >= Self.lostAfter { return .lost }
            return .connecting
        }
    }

    public func phase(_ status: ConnectionStatus, now: Date = Date()) -> ConnectionPhase {
        phase(status.state, slow: status.slow, updating: status.updating, now: now)
    }
}

/// When the line shows (lead #2490, plan 1; the same on Android, #2503): Waiting for Network, Connecting and Updating
/// only once the trouble has lasted a second — counted from the moment it left normal, not again at each change from
/// one of them to another — so a blip never flashes; Mac Not Found, Unpaired and Certificate Changed at once; back to
/// normal, gone at once.
public struct ConnectionLine: Sendable, Equatable {
    public static let grace: TimeInterval = 1

    /// When the connection last left normal; nil while it is normal.
    public private(set) var troubleSince: Date?

    public init(troubleSince: Date? = nil) {
        self.troubleSince = troubleSince
    }

    /// The phase as it is at `now`.
    public mutating func saw(_ phase: ConnectionPhase, at now: Date) {
        if phase.isNormal {
            troubleSince = nil
        } else if troubleSince == nil {
            troubleSince = now
        }
    }

    /// What the line says at `now`; nil for no line.
    public func shown(_ phase: ConnectionPhase, at now: Date) -> ConnectionPhase? {
        if phase.isNormal { return nil }
        guard phase.isTransient else { return phase }
        guard let since = troubleSince, now.timeIntervalSince(since) >= Self.grace else { return nil }
        return phase
    }

    /// When a line not shown yet is due, to look again then.
    public func due(_ phase: ConnectionPhase) -> Date? {
        guard phase.isTransient, let since = troubleSince else { return nil }
        return since.addingTimeInterval(Self.grace)
    }
}
