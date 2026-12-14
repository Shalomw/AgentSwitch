import CoreGraphics

/// A message pulled to the left to answer it, as Telegram's (user #991): one drag's state, from its first move to its
/// last. To the left only (a drag to the right is the system's way back), and only when its first move is more sideways
/// than up or down (the timeline's scroll keeps those). It follows the finger; past `answers` it gives way less.
public struct ReplySwipe: Equatable, Sendable {
    /// How far it is pulled to answer when let go.
    public static let answers: CGFloat = 60

    /// Whether the drag is a sideways one: settled at its first move, nil before.
    public private(set) var sideways: Bool?
    /// Where the message is drawn: 0, or to the left.
    public private(set) var offset: CGFloat = 0

    public init() {}

    /// The finger at `t` from where it began.
    public mutating func follow(_ t: CGSize) {
        if sideways == nil { sideways = abs(t.width) > abs(t.height) * 1.5 && t.width < 0 }
        guard sideways == true else { return }
        let pulled = min(0, t.width)
        offset = pulled > -Self.answers ? pulled : -Self.answers + (pulled + Self.answers) * 0.3
    }

    /// Let go at `t` (review #1071: where the finger is then, not where it last moved): a sideways drag still more
    /// sideways than not, at least `answers` to the left.
    public func answers(at t: CGSize) -> Bool {
        sideways == true && t.width <= -Self.answers && abs(t.height) < abs(t.width)
    }
}
