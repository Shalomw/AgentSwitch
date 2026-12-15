import Foundation

/// When the phone tries the Mac again by itself (lead #2490, plan 3; the same on Android, #2503): the first try the
/// moment the trouble begins, then 1, 1, 2 and 4 seconds after the 1st to 4th failure in a row, 8 seconds after the
/// 5th and every one after it. Each wait is drawn from 80 to 120 % of its step, so phones that lost the same Mac do not
/// all come back on the same beat (WeChat's Mars adds a random wait for the same reason). Telegram's iOS client keeps
/// much the same pace: at once, 1 s, 1 s…, then 8 s for good.
public struct RetrySchedule: Sendable {
    /// The wait after the n-th failure in a row, n from 0 (the try when the trouble begins: no wait); the last one
    /// for every failure after.
    public let steps: [Duration]
    /// How far a wait strays from its step, either way: 0.2 is 80 to 120 %.
    public let jitter: Double

    public init(steps: [Duration], jitter: Double = 0.2) {
        precondition(!steps.isEmpty, "a schedule needs one step")
        self.steps = steps
        self.jitter = jitter
    }

    public static let standard = RetrySchedule(steps: [.zero, .seconds(1), .seconds(1), .seconds(2), .seconds(4), .seconds(8)])

    /// The wait after `failures` failed selections in a row; `random` from 0 to 1, 0.5 being the step itself.
    public func delay(afterFailures failures: Int, random: Double) -> Duration {
        let step = steps[min(max(failures, 0), steps.count - 1)]
        let r = min(max(random, 0), 1)
        return step * (1 + jitter * (2 * r - 1))
    }
}
