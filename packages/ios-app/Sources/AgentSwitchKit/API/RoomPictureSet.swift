import Foundation

/// The pictures a picture viewer pages through, and the one it opens on (user #813, as the Mac's RoomPictureViewer of
/// user #554): every picture the loaded room's messages came with, in the order they were sent, each once; one tapped
/// that is not among them (named in a message's words, or in a topic's reply the room has not) after them.
public struct RoomPictureSet: Equatable, Identifiable, Sendable {
    public struct Item: Equatable, Sendable {
        public let path: String
        /// Who sent it and when, and in which message; 0 for one that is not among the room's.
        public let from: String
        public let at: Int64
        public let seq: Int
        public var date: Date { Date(timeIntervalSince1970: TimeInterval(at) / 1000) }
    }

    public let items: [Item]
    /// The one it opens on.
    public let start: Int
    public var id: String { items.indices.contains(start) ? "\(start)|\(items[start].path)" : "" }

    public init(items: [Item], start: Int) {
        self.items = items
        self.start = items.isEmpty ? 0 : min(max(start, 0), items.count - 1)
    }

    /// The pictures of `messages` (deleted ones left out), opened on `tapped`.
    public static func of(_ messages: [RoomMessage], tapped: String) -> RoomPictureSet {
        var all: [Item] = []
        var seen = Set<String>()
        for message in messages where !message.deleted {
            for file in message.files where RoomMessage.isPicture(file) && seen.insert(file).inserted {
                all.append(Item(path: file, from: message.from, at: message.at, seq: message.seq))
            }
        }
        if !seen.contains(tapped) { all.append(Item(path: tapped, from: "", at: 0, seq: 0)) }
        return RoomPictureSet(items: all, start: all.firstIndex { $0.path == tapped } ?? 0)
    }
}
