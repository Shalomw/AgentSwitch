/// The name the user goes by (user #591; the Mac's `Room.youName`), the same in every room of a Mac — kept for each Mac
/// by its fingerprint (review #1037: one for all, a Mac's name read late was another's): what is said is the name on
/// the Mac now shown, "You" before it has said one.
public enum YourName {
    /// Each Mac's name, and whether the Mac itself said it (a fresh read, a rename it took) or it came from a room kept
    /// on the phone — which stands only until the Mac has said one (review #1159). A name the Mac said is none is
    /// kept as such, apart from never read.
    private struct Known { var name: String?; var said: Bool }
    /// The names, and how many renames each Mac has taken (review #2388): one lock for both, so a read's name is
    /// weighed against the renames as it is written.
    private struct State { var known: [String: Known] = [:]; var renames: [String: Int] = [:] }
    private static let state = LockedBox(State())
    private static let shownMac = LockedBox<String?>(nil)

    /// The Mac on the screen, by its fingerprint; nil: none.
    public static var mac: String? { shownMac.value }

    /// Another Mac shown (or none).
    public static func show(_ mac: String?) { shownMac.withLock { $0 = mac } }

    /// `name` read from `mac` (a room's seat, the followed topics); nil: it has none. `kept`: read from a room kept on
    /// the phone, not from the Mac now — shown only while the Mac has said nothing yet, never over what it said.
    /// `since`: the renames the Mac had taken when the read began (`renames`) — one taken since makes what it read old
    /// (review #2388), and it is not written.
    public static func note(_ name: String?, mac: String?, kept: Bool = false, since: Int? = nil) {
        guard let mac else { return }
        state.withLock { s in
            if kept, s.known[mac]?.said == true { return }
            if let since, s.renames[mac, default: 0] != since { return }
            s.known[mac] = Known(name: name, said: !kept)
        }
    }

    /// The user renamed themselves on `mac` and it took `name`: what a read begun before it says is old.
    public static func renamed(_ name: String?, mac: String?) {
        guard let mac else { return }
        state.withLock { s in
            s.renames[mac, default: 0] += 1
            s.known[mac] = Known(name: name, said: true)
        }
    }

    /// How many renames `mac` has taken: a read takes it as it begins and notes what it says `since` it.
    public static func renames(_ mac: String?) -> Int {
        guard let mac else { return 0 }
        return state.value.renames[mac, default: 0]
    }

    public static func of(_ mac: String?) -> String? {
        guard let mac else { return nil }
        return state.value.known[mac]?.name
    }

    /// The name on the Mac shown.
    public static var shown: String? { of(mac) }

    /// What the user is called where "You" was written, on `mac`.
    public static func word(_ mac: String?) -> String { of(mac) ?? "You" }
}
