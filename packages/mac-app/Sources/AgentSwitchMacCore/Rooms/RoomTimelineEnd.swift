import CoreGraphics

/// Whether a room's timeline is at its end (review #1995): measured from where going to the end puts it, with the
/// same slack whatever is kept clear under its last row — the room of the line of who is answering (user #1978) or
/// not. Measured from the last row instead, that room counted as nearness too: read back 45 points, the timeline was
/// still at its end, showed no `↓ Latest`, and was taken back down by the next message.
public enum RoomTimelineEnd {
    /// As near as the table took for its end before the room was kept: 24 over its last row, with 14 under it.
    public static let slack: CGFloat = 38

    /// `offset`: where the timeline is scrolled to; `end`: where going to its end scrolls it.
    public static func reached(offset: CGFloat, end: CGFloat) -> Bool { end - offset <= slack }
}
