import Foundation

// Settings › Storage (docs/files-v0.md §17, user #1031, #1034; as the Mac's AgentSwitchMacCore/Storage — the packages
// share no code): what the Mac's service measures and clears — each room's shared folder, its caches and what nobody
// owns any more. Its `label`, `note`, `busy` and `left` are shown as they are.

/// `GET /storage`.
public struct StorageReport: Decodable, Equatable, Sendable {
    public struct Room: Decodable, Hashable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let bytes: Int64
        public let files: Int

        public init(id: String, name: String, bytes: Int64, files: Int) { self.id = id; self.name = name; self.bytes = bytes; self.files = files }
    }

    public struct Place: Decodable, Equatable, Sendable, Identifiable {
        public let key: String
        /// `cache` or `orphan`.
        public let group: String
        public let label: String
        public let note: String
        public let bytes: Int64
        public let items: Int
        /// Why it cannot be cleared now (an update being downloaded); nil: it can.
        public let busy: String?

        public var id: String { key }

        public init(key: String, group: String, label: String, note: String, bytes: Int64, items: Int, busy: String? = nil) {
            self.key = key; self.group = group; self.label = label; self.note = note; self.bytes = bytes; self.items = items; self.busy = busy
        }
    }

    public let rooms: [Room]
    public let places: [Place]

    public init(rooms: [Room], places: [Place]) { self.rooms = rooms; self.places = places }

    /// The rooms, the largest first (the service sorts them; kept so whatever it sends).
    public var roomsBySize: [Room] { rooms.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name } }
    public var caches: [Place] { places.filter { $0.group == "cache" } }
    public var orphans: [Place] { places.filter { $0.group == "orphan" } }
}

/// `POST /storage/clear`.
public struct StorageCleared: Decodable, Equatable, Sendable {
    public struct Result: Decodable, Equatable, Sendable {
        public let key: String
        public let bytes: Int64
        public let items: Int
        public let error: String?
        /// Why some of it stayed (attachments whose pictures could not be kept, folders the Trash would not take).
        public let left: String?
    }

    public let results: [Result]
    public let report: StorageReport

    public var freed: Int64 { results.reduce(0) { $0 + $1.bytes } }

    /// What to say of each place that did not all go: `“label”：why`, the service's words.
    public func problems(labels: [String: String]) -> [String] {
        results.flatMap { r in [r.error, r.left].compactMap { $0 }.map { "“\(labels[r.key] ?? r.key)”：\($0)" } }
    }
}

/// `POST /rooms/:id/files/remove`: each path's outcome, and what it freed.
public struct RoomFilesRemoved: Decodable, Equatable, Sendable {
    public struct Result: Decodable, Equatable, Sendable, Identifiable {
        public let path: String
        public let size: Int64?
        public let error: String?
        public var id: String { path }
    }

    public let results: [Result]
    public let freed: Int64
}

private struct StorageKeysBody: Encodable { let keys: [String] }
private struct RoomPathsBody: Encodable { let paths: [String] }

public extension AgentSwitchAPI {
    /// The Mac's storage; a Mac from before it answers 404 (`StorageWords.older`).
    func storage() async throws -> StorageReport {
        try await perform("GET", ["storage"], query: [], body: nil, timeout: 60)
    }

    /// The places of `keys` cleared, in the service's own order; one clearing at a time (409 while another runs).
    func clearStorage(_ keys: [String]) async throws -> StorageCleared {
        try await send("POST", ["storage", "clear"], body: StorageKeysBody(keys: keys), timeout: 300)
    }

    /// Files of a room's shared folder deleted, by their paths as `roomFiles` lists them.
    func removeRoomFiles(_ paths: [String], in room: String) async throws -> RoomFilesRemoved {
        try await send("POST", ["rooms", room, "files", "remove"], body: RoomPathsBody(paths: paths), timeout: 120)
    }
}

/// The page's sentences (the Mac's) and the quick picks of a room's files.
public enum StorageWords {
    /// `1.2 GB · 34 个文件`.
    public static func room(_ room: StorageReport.Room) -> String { "\(FileSize.short(room.bytes)) · \(room.files) 个文件" }

    public static func freed(_ bytes: Int64) -> String { "已释放 \(FileSize.short(bytes))。" }

    /// A Mac whose service has no `/storage`.
    public static let older = "Mac 需要更新到新版本，才能在这里查看和清理它的存储。"

    /// The question before a place is cleared: the shared folders of deleted rooms go to the Trash, the rest is gone.
    public static func clearQuestion(_ places: [StorageReport.Place]) -> (title: String, message: String) {
        let bytes = places.reduce(0) { $0 + $1.bytes }
        let title = places.count == 1 ? "清理“\(places[0].label)”？" : "清理这 \(places.count) 项？"
        let trash = places.contains { $0.key == "room-folders" }
        let gone = places.contains { $0.key != "room-folders" }
        var message = "将释放约 \(FileSize.short(bytes))。"
        if trash { message += gone ? "已删除群留下的共享文件夹会移到废纸篓，其余删除后无法恢复。" : "这些文件夹会移到废纸篓，需要时还能从那里找回。" }
        else { message += "删除后无法恢复。" }
        return (title, message)
    }

    /// `Move to Trash` when all that goes is the shared folders of deleted rooms.
    public static func clearWord(_ places: [StorageReport.Place]) -> String {
        !places.isEmpty && places.allSatisfy { $0.key == "room-folders" } ? "Move to Trash" : "Clear"
    }

    public static func removeQuestion(count: Int, bytes: Int64) -> (title: String, message: String) {
        ("删除 \(count) 个文件（\(FileSize.short(bytes))）？", "删除后无法恢复。")
    }

    /// `All Pictures`: the pictures among the files.
    public static func pictures(_ files: [RoomFile]) -> Set<String> {
        Set(files.filter { RoomMessage.isPicture($0.path) }.map(\.path))
    }

    /// `Older Than 30 Days`: the files last changed 30 days or more before `now`.
    public static func older(_ files: [RoomFile], than days: Int = 30, now: Date = Date()) -> Set<String> {
        let edge = now.addingTimeInterval(-Double(days) * 86_400)
        return Set(files.filter { $0.modified <= edge }.map(\.path))
    }
}
