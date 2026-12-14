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
        /// The message it was tapped in, where it is drawn small: `seq`, but for one that is not among the room's.
        public var source: Int
        public var date: Date { Date(timeIntervalSince1970: TimeInterval(at) / 1000) }
        /// Where the viewer opens out of and closes into: the picture in its message (review #1064: the same picture sent
        /// twice is two places).
        public var zoomID: String { RoomPictureSet.zoomID(seq: source, path: path) }

        public init(path: String, from: String, at: Int64, seq: Int, source: Int? = nil) {
            self.path = path
            self.from = from
            self.at = at
            self.seq = seq
            self.source = source ?? seq
        }
    }

    public let items: [Item]
    /// The one it opens on.
    public let start: Int
    public var id: String { items.indices.contains(start) ? "\(start)|\(items[start].zoomID)" : "" }

    public init(items: [Item], start: Int) {
        self.items = items
        self.start = items.isEmpty ? 0 : min(max(start, 0), items.count - 1)
    }

    /// A picture drawn small in the message `seq`.
    public static func zoomID(seq: Int, path: String) -> String { "\(seq)|\(path)" }

    /// The pictures of `messages` (deleted ones left out), opened on `tapped` in the message `seq`. A picture sent again
    /// is paged through once, where it first was — as the one tapped, when it is (review #1064: its sender and time).
    public static func of(_ messages: [RoomMessage], tapped: String, in seq: Int = 0) -> RoomPictureSet {
        var all: [Item] = []
        var place: [String: Int] = [:]
        for message in messages where !message.deleted {
            for file in message.files where RoomMessage.isPicture(file) {
                let item = Item(path: file, from: message.from, at: message.at, seq: message.seq)
                if let i = place[file] {
                    if file == tapped, message.seq == seq { all[i] = item }
                } else {
                    place[file] = all.count
                    all.append(item)
                }
            }
        }
        // Tapped where words name it, it opens out of there.
        if let i = place[tapped], seq != 0 { all[i].source = seq }
        if place[tapped] == nil {
            place[tapped] = all.count
            all.append(Item(path: tapped, from: "", at: 0, seq: 0, source: seq))
        }
        return RoomPictureSet(items: all, start: place[tapped] ?? 0)
    }
}
