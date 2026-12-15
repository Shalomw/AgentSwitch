import Foundation

/// The names offered while an `@…` is typed in one of a room's boxes — its own, or a topic's reply box (user #2520: the
/// topic's offered nothing): the members whose name begins with what follows the `@`, and `all`. The keys move among
/// them, take one or put them away; the one taken is written in place of the `@…`.
public struct RoomNameOffer: Equatable, Sendable {
    public private(set) var names: [String] = []
    /// The one the keys are on.
    public private(set) var index = 0

    public init() {}

    public enum Key: Sendable { case up, down, take, close }

    /// The box's text and caret (UTF-16) now: the names for the `@…` the caret is in, none when it is in none.
    public mutating func typed(_ text: String, caret: Int, in room: Room?) {
        let at = min(max(caret, 0), (text as NSString).length)
        guard let room, let query = RoomText.mention(in: text, caret: at)?.query else { return close() }
        let next = RoomText.offered(query, in: room)
        if next != names { names = next; index = 0 }
    }

    /// A key of the box while names are offered: up and down move, `take` gives the name the keys are on, `close` puts
    /// them away. Nil but for `take`.
    public mutating func key(_ key: Key) -> String? {
        guard !names.isEmpty else { return nil }
        switch key {
        case .up: index = (index + names.count - 1) % names.count
        case .down: index = (index + 1) % names.count
        case .take: return names[min(index, names.count - 1)]
        case .close: close()
        }
        return nil
    }

    public mutating func close() {
        if !names.isEmpty { names = [] }
        index = 0
    }

    /// What taking `handle` writes: in place of the `@…` the caret is in, or the text's end completed when it is in
    /// none (the caret not known yet).
    public enum Taking: Equatable, Sendable {
        case replace(NSRange, String)
        case whole(String)
    }

    public static func taking(_ handle: String, in text: String, caret: Int?) -> Taking {
        let at = min(caret ?? Int.max, (text as NSString).length)
        if let range = RoomText.mention(in: text, caret: at)?.range { return .replace(range, "@\(handle) ") }
        return .whole(RoomText.completing(text, with: handle))
    }
}
