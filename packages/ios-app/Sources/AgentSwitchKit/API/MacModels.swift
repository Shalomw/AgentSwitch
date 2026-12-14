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
        return runsAnother(than: before)
    }

    /// Another version runs than when `before` was read.
    func runsAnother(than before: AppUpdateInfo?) -> Bool {
        if let running, let was = before?.running, running != was { return true }
        return false
    }

    /// The last outcome when it failed and is about the version running now (review #994): a refusal or a putting back
    /// leaves the version it was tried from running, so a failure from another version is an older one's, told by a
    /// Mac that has since changed. The new one's own outcome is written by the old copy a moment after the new one
    /// answers, so the first answers after a restart still carry the one before. Kept when either side does not say.
    public var failure: UpdateOutcome? {
        guard let last, !last.ok else { return nil }
        if let running, !last.from.isEmpty, last.from != running { return nil }
        return last
    }
}

/// An install the phone asked of one Mac, waited on above the settings page (review #994): the page goes when the link
/// drops, the wait does not, and is taken up again when the page is back.
public struct InstallWait: Sendable, Equatable {
    /// What the Mac said before it was asked.
    public let before: AppUpdateInfo?
    /// When the phone stops asking and says the outcome is not known.
    public let until: Date
    /// When another version was first seen running with the outcome not told yet.
    public private(set) var newSince: Date?
    /// The time ran out with no outcome.
    public private(set) var unconfirmed = false

    /// How long the phone asks; and, once another version runs, how much longer it waits for the old copy to write how
    /// the switch went.
    public static let span: TimeInterval = 180
    public static let grace: TimeInterval = 15

    public init(before: AppUpdateInfo?, asked: Date = Date()) { self.before = before; until = asked.addingTimeInterval(Self.span) }

    public enum Step: Equatable { case waiting, done, unconfirmed }

    /// One answer of `GET /update` (nil: none, the Mac restarting or out of reach) at `now`.
    public mutating func step(_ info: AppUpdateInfo?, at now: Date = Date()) -> Step {
        if let info {
            if let last = info.last, last != before?.last { return .done }
            if info.runsAnother(than: before) {
                let since = newSince ?? now
                newSince = since
                if now >= since.addingTimeInterval(Self.grace) { return .done }
            } else if let running = info.running, running == before?.running {
                // The version from before runs again (put back, or the new one never held): what was seen is void
                // (review #1010). No answer at all is the Mac restarting and keeps it.
                newSince = nil
            }
        }
        if now >= until {
            // Another version runs: it is installed, whatever the old copy did not get to write.
            if newSince != nil { return .done }
            unconfirmed = true
            return .unconfirmed
        }
        return unconfirmed ? .unconfirmed : .waiting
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
