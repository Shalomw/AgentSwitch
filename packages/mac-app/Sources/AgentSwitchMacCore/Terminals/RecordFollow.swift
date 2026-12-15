/// What a pane's simple view does with the record it follows when the terminals' list says something of its terminal
/// (docs/simple-view-v0.md §5.2): start it anew, or keep it.
public enum RecordFollow: Equatable, Sendable {
    /// Start the record of `session` from its start; nil: the terminal has no session yet — read already, nothing to
    /// read (a Codex or agy terminal before its first message; Claude Code has one as it starts).
    case begin(harness: String, session: String?)
    case keep

    /// `newTerminal`: the pane has just turned to this terminal (what it followed is gone). `told`: the session the
    /// record's own stream last named, which outranks the list's a few seconds behind it. `followed` and
    /// `followedHarness`: what the record follows now. `listed` and `listedHarness`: what the list says.
    ///
    /// A terminal just turned to always begins (lead #2539: one with no session yet compared its nil with the nil the
    /// turn left, kept, and was never read — the pane spun for good).
    public static func step(newTerminal: Bool, told: String?, followed: String?, followedHarness: String,
                            listed: String?, listedHarness: String) -> RecordFollow {
        if !newTerminal {
            // The agent says which session it writes a moment after it starts; a `/clear` or a fork changes it. Once
            // the record's stream has named one, it is the one followed (it says a change at once).
            if let told, told != listed { return .keep }
            guard listed != followed || listedHarness != followedHarness else { return .keep }
        }
        return .begin(harness: listedHarness, session: listed)
    }
}
