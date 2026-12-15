/// A pane's record read one page at a time: asked again while one is on its way, it is read once more after that one.
/// Started over (another session, another terminal), what was on its way is let go and the next asking reads at once
/// (review #2552: terminal A's slow read, then B's session named — B's read only set "again", A's came back to a session
/// changed and stopped there, and B was never read: the pane turned for good).
@MainActor
public final class RecordReads {
    /// Counted up as it starts over: a reading of a round before is not taken, nor does it read again.
    public private(set) var round = 0
    private var reading = false
    private var again = false

    public init() {}

    /// What is on its way is let go: the next asking reads at once.
    public func restart() {
        round += 1
        reading = false
        again = false
    }

    /// One reading by `read`, now or after the one on its way. `read` is given whether it is still of the round now, to
    /// ask before it takes what it read.
    public func ask(_ read: @escaping @MainActor (_ current: @escaping @MainActor () -> Bool) async -> Void) {
        if reading { again = true; return }
        reading = true
        let mine = round
        let current: @MainActor () -> Bool = { [weak self] in self?.round == mine }
        Task { [weak self] in
            repeat {
                // Started over before it began (another session at once, the pane put away): nothing read (review #2573).
                guard self?.round == mine else { return }
                self?.again = false
                await read(current)
            } while self?.round == mine && self?.again == true
            if self?.round == mine { self?.reading = false }
        }
    }
}
