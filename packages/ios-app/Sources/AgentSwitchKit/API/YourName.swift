/// The name the user goes by (user #591; the Mac's `Room.youName`), the same in every room of a Mac — kept for each Mac
/// by its fingerprint (review #1037: one for all, a Mac's name read late was another's): what is said is the name on
/// the Mac now shown, "You" before it has said one.
public enum YourName {
    private static let names = LockedBox<[String: String]>([:])
    private static let shownMac = LockedBox<String?>(nil)

    /// The Mac on the screen, by its fingerprint; nil: none.
    public static var mac: String? { shownMac.value }

    /// Another Mac shown (or none).
    public static func show(_ mac: String?) { shownMac.withLock { $0 = mac } }

    /// `name` read from `mac` (a room's seat, a rename it took); nil: it has none.
    public static func note(_ name: String?, mac: String?) {
        guard let mac else { return }
        names.withLock { $0[mac] = name }
    }

    public static func of(_ mac: String?) -> String? {
        guard let mac else { return nil }
        return names.value[mac]
    }

    /// The name on the Mac shown.
    public static var shown: String? { of(mac) }

    /// What the user is called where "You" was written, on `mac`.
    public static func word(_ mac: String?) -> String { of(mac) ?? "You" }
}
