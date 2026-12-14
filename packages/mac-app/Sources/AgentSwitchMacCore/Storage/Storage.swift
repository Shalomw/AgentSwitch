import Foundation

// Settings › Storage (docs/files-v0.md §17, user #1031, #1034): what a node's service measures and clears — each
// room's shared folder, its caches and what nobody owns any more — and what this Mac keeps of its own. The service's
// `label` and `note` are shown as they are.

/// `GET /storage`.
public struct StorageReport: Decodable, Equatable, Sendable {
    public struct Room: Decodable, Equatable, Sendable, Identifiable {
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
    }

    public let results: [Result]
    public let report: StorageReport

    public var freed: Int64 { results.reduce(0) { $0 + $1.bytes } }
    public var errors: [String] { results.compactMap(\.error) }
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

public extension DaemonClient {
    func storage() async throws -> StorageReport {
        try decode(StorageReport.self, try await call("GET", "/storage", timeout: 60))
    }

    func clearStorage(_ keys: [String]) async throws -> StorageCleared {
        try decode(StorageCleared.self, try await call("POST", "/storage/clear", body: try JSONEncoder().encode(["keys": keys]), timeout: 300))
    }

    /// Paths as `GET /rooms/:id/files` lists them (under the shared folder).
    func removeRoomFiles(_ paths: [String], in room: String) async throws -> RoomFilesRemoved {
        try decode(RoomFilesRemoved.self, try await call("POST", "/rooms/\(DaemonClient.segment(room))/files/remove",
                                                         body: try JSONEncoder().encode(["paths": paths]), timeout: 120))
    }
}

/// The page's sentences and the quick picks of a room's files.
public enum StorageWords {
    /// `1.2 GB · 34 个文件`.
    public static func room(_ room: StorageReport.Room) -> String { "\(FilesText.size(room.bytes, short: false)) · \(room.files) 个文件" }

    public static func freed(_ bytes: Int64) -> String { "已释放 \(FilesText.size(bytes, short: false))。" }

    /// The question before a place is cleared: the shared folders of deleted rooms go to the Trash, the rest is gone.
    public static func clearQuestion(_ places: [StorageReport.Place]) -> (title: String, message: String) {
        let bytes = places.reduce(0) { $0 + $1.bytes }
        let title = places.count == 1 ? "清理“\(places[0].label)”？" : "清理这 \(places.count) 项？"
        let trash = places.contains { $0.key == "room-folders" }
        let gone = places.contains { $0.key != "room-folders" }
        var message = "将释放约 \(FilesText.size(bytes, short: false))。"
        if trash { message += gone ? "已删除群留下的共享文件夹会移到废纸篓，其余删除后无法恢复。" : "这些文件夹会移到废纸篓，需要时还能从那里找回。" }
        else { message += "删除后无法恢复。" }
        return (title, message)
    }

    public static func removeQuestion(count: Int, bytes: Int64) -> (title: String, message: String) {
        ("删除 \(count) 个文件（\(FilesText.size(bytes, short: false))）？", "删除后无法恢复。")
    }

    /// The dissolve question's extra sentence when the shared folder holds something (brief §4).
    public static func dissolveFolder(bytes: Int64, files: Int) -> String? {
        guard files > 0 || bytes > 0 else { return nil }
        return "共享文件夹（\(FilesText.size(bytes, short: false))）会移到废纸篓。"
    }

    /// `All Pictures`: the pictures among the files.
    public static func pictures(_ files: [RoomFiles.File]) -> Set<String> {
        Set(files.filter { TerminalDraft.isImage(name: $0.path) }.map(\.path))
    }

    /// `Older Than 30 Days`: the files last changed 30 days or more before `now`.
    public static func older(_ files: [RoomFiles.File], than days: Int = 30, now: Date = Date()) -> Set<String> {
        let edge = now.addingTimeInterval(-Double(days) * 86_400)
        return Set(files.filter { $0.date <= edge }.map(\.path))
    }
}

/// What this Mac's app keeps of its own on disk (brief §3): the copies fetched from other nodes to preview and open —
/// the Files column's (`agentswitch-files-<n>`) and a room's (`agentswitch-room-files`) — in the temporary folder.
/// Never the Downloads folder, nor the terminals' attachments (`agentswitch-attach`, the service's). Links are counted
/// and removed as themselves.
public enum MacFetchedCopies {
    public static func folders(in temporary: URL = FileManager.default.temporaryDirectory) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
        return names.filter { $0 == "agentswitch-room-files" || $0.hasPrefix("agentswitch-files-") && $0 != "agentswitch-files-preview" }
            .sorted().map { temporary.appendingPathComponent($0, isDirectory: true) }
    }

    /// Bytes and files under the folders, nothing followed through a link.
    public static func measure(in temporary: URL = FileManager.default.temporaryDirectory) -> (bytes: Int64, files: Int) {
        var bytes: Int64 = 0, files = 0
        for folder in folders(in: temporary) {
            guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey], options: []) else { continue }
            for case let url as URL in walk {
                let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                if v?.isSymbolicLink == true { files += 1; continue }
                if v?.isRegularFile == true { files += 1; bytes += Int64(v?.fileSize ?? 0) }
            }
        }
        return (bytes, files)
    }

    /// Removes the folders (a link in them goes as a link). What it freed.
    @discardableResult
    public static func clear(in temporary: URL = FileManager.default.temporaryDirectory) -> (bytes: Int64, files: Int) {
        let had = measure(in: temporary)
        for folder in folders(in: temporary) { try? FileManager.default.removeItem(at: folder) }
        let left = measure(in: temporary)
        return (had.bytes - left.bytes, had.files - left.files)
    }
}
