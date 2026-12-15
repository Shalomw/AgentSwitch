import Foundation

/// Which of the cards (Live Activities) on show the app keeps, and when it ends that one with nothing to show (lead
/// #2017, review #2023, #2036, #2060): the one the Mac said it keeps (its registration's `card`) is the one, else the
/// first; the others go. With nothing to show the Mac's is left to the Mac — ended here only after `keepFor` of nothing
/// for that very card — and any other is ended at once.
public struct LiveCardKeeping: Sendable {
    /// How long the Mac's card may stay with nothing to show before the app ends it itself (the Mac's end lost, or the
    /// Mac gone).
    public static let keepFor: TimeInterval = 30

    /// The card that has had nothing to show, and since when: counted for that card alone.
    private var empty: (id: String, since: Date)?

    public init() {}

    /// The card to keep of `ids` (those on show, in ActivityKit's order).
    public static func pick(_ ids: [String], keptByMac: String?) -> String? {
        if let kept = keptByMac, ids.contains(kept) { return kept }
        return ids.first
    }

    /// Nothing to show: whether card `id` (nil: none on show) is ended now.
    public mutating func endsWithNothing(_ id: String?, keptByMac: String?, now: Date) -> Bool {
        guard let id, id == keptByMac else { empty = nil; return id != nil }
        if empty?.id != id { empty = (id, now) }
        return now.timeIntervalSince(empty?.since ?? now) >= Self.keepFor
    }

    /// Something to show: the count of nothing starts over.
    public mutating func showing() { empty = nil }
}
