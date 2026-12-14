import Foundation

/// A newer AgentSwitch.app waiting on the Mac, and how the last switch went (assistant-v0 §5). Build times are the ISO
/// strings of the Mac's build script.
public struct AppUpdateInfo: Decodable, Sendable, Equatable {
    public let running: String?
    public let staged: String?
    public let last: UpdateOutcome?

    public var canInstall: Bool { staged != nil }

    public init(running: String?, staged: String?, last: UpdateOutcome?) { self.running = running; self.staged = staged; self.last = last }

    /// An install asked for while `before` was so has ended (review #965): the Mac told a new outcome (installed, not
    /// installed and why, put back), or another version runs. Until then the phone says it is installing.
    public func settles(_ before: AppUpdateInfo?) -> Bool {
        if let last, last != before?.last { return true }
        if let running, let was = before?.running, running != was { return true }
        return false
    }
}

public struct UpdateOutcome: Decodable, Sendable, Equatable {
    public let ok: Bool
    public let reverted: Bool
    public let from: String
    public let to: String
    public let reason: String
    /// When the Mac wrote it (ms); nil from a Mac before it said so.
    public let at: Int64?

    public init(ok: Bool, reverted: Bool = false, from: String = "", to: String = "", reason: String = "", at: Int64? = nil) {
        self.ok = ok; self.reverted = reverted; self.from = from; self.to = to; self.reason = reason; self.at = at
    }
}

struct InstallRequested: Decodable { let requested: Bool }
