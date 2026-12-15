import AgentSwitchLive
import Foundation

/// Whether a turn's end (`GET /live`'s `ended`, new: `LiveResults`) is told as a notification (lead #2052, #2066, #2069,
/// review #2064, #2083): never with the app in front — the app shows it; not where a card on show carries it — on show
/// by itself or listed, the app's update or the Mac's push; asked once the app has updated its card and again after
/// `wait`, for a card the Mac pushes. Rather twice now and then than not at all: a card that does not carry it does not
/// stop the notification.
///
/// Since user #2235 only the user's own turns are told — one a room's message started is shown, not told — and not where
/// the current Mac tells them itself (lead #2267: on its card, several within 15 s as one, or as a notification where no
/// card of its shows): the app would ring a second time.
public enum LiveEndNotice {
    /// How long the app waits for a card the Mac pushes before it tells of the end itself.
    public static let wait: TimeInterval = 4

    /// After `wait`: the end told, the app in front or not, the cards on show then; `macTells`: the current Mac pushes the
    /// ends of the user's own turns itself.
    public static func tells(_ end: LiveFeed.End, inFront: Bool, cards: [LiveState], macTells: Bool = false) -> Bool {
        !end.byRoom && !inFront && !macTells && !cards.contains { carries($0, end) }
    }

    /// The card says this end: on show by itself or listed, the same terminal's end at the same time.
    public static func carries(_ card: LiveState, _ end: LiveFeed.End) -> Bool {
        let same = { (e: LiveState.End) in e.id == end.id && abs(e.at.timeIntervalSince(end.at)) < 0.5 }
        return card.result.map(same) == true || card.endedList.contains(where: same)
    }
}
