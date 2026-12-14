/// The name the user goes by (user #591; the Mac's `Room.youName`), the same in every room of a Mac — kept for each Mac
/// by its fingerprint (review #1037: one for all, a Mac's name read late was another's): what is said is the name on
/// the Mac now shown, "You" before it has said one.
public enum YourName {
    /// Each Mac's name, and whether the Mac itself said it (a fresh read, a rename it took) or it came from a room kept
    /// on the phone — which stands only until the Mac has said one (review #1159). A name the Mac said is none is
    /// kept as such, apart from never read.
    private struct Known { var name: String?; var said: Bool }
    private static let names = LockedBox<[String: Known]>([:])
    private static let shownMac = LockedBox<String?>(nil)

    /// The Mac on the screen, by its fingerprint; nil: none.
    public static var mac: String? { shownMac.value }

    /// Another Mac shown (or none).
    public static func show(_ mac: String?) { shownMac.withLock { $0 = mac } }

    /// `name` read from `mac` (a room's seat, a rename it took); nil: it has none. `kept`: read from a room kept on the
    /// phone, not from the Mac now — shown only while the Mac has said nothing yet, never over what it said.
    public static func note(_ name: String?, mac: String?, kept: Bool = false) {
        guard let mac else { return }
        names.withLock { known in
            if kept, known[mac]?.said == true { return }
            known[mac] = Known(name: name, said: !kept)
        }
    }

    public static func of(_ mac: String?) -> String? {
        guard let mac else { return nil }
        return names.value[mac]?.name
    }

    /// The name on the Mac shown.
    public static var shown: String? { of(mac) }

    /// What the user is called where "You" was written, on `mac`.
    public static func word(_ mac: String?) -> String { of(mac) ?? "You" }
}
