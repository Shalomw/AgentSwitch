/// Which Mac the app is on, as a count moved on at each change (review #1037 §5): an action takes its ticket before its
/// first wait, and what it brings back — a list, a widget's copy, an alert, an error, a page to open — is kept only
/// while the ticket is still the one now. A Mac's answer coming late, after another was chosen, goes nowhere.
@MainActor
public final class MacTurn {
    public private(set) var ticket = 0

    public init() {}

    /// Another Mac: every ticket taken before is spent.
    public func next() { ticket += 1 }

    public func isNow(_ ticket: Int) -> Bool { ticket == self.ticket }
}
