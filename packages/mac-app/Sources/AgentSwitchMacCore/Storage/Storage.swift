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
        /// Why some of it stayed (attachments whose pictures could not be kept, folders the Trash would not take).
        public let left: String?
    }

    public let results: [Result]
    public let report: StorageReport

    public var freed: Int64 { results.reduce(0) { $0 + $1.bytes } }
    public var errors: [String] { results.flatMap { [$0.error, $0.left].compactMap { $0 } } }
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

/// What this Mac's app keeps of its own on disk (brief §3): the copies fetched from other nodes to preview and open, in
/// the temporary folder. Made in the app's own folder (`agentswitch-mac-copies/files-<8>` for a Files column's,
/// `agentswitch-mac-copies/room-files/<room>` for a room's); before that they were `agentswitch-files-<8 hex>` and
/// `agentswitch-room-files`, which are matched by exactly that form (review #1130). Each folder must be a folder itself —
/// none that is a link, nothing of another name, never the Downloads folder nor the terminals' attachments
/// (`agentswitch-attach`, the service's). Folders in use (`keeping`: a Files column open, a room's file shown) are neither
/// counted nor removed. Links inside are counted and removed as themselves.
public enum MacFetchedCopies {
    public static let rootName = "agentswitch-mac-copies"

    public static func root(in temporary: URL = FileManager.default.temporaryDirectory) -> URL {
        temporary.appendingPathComponent(rootName, isDirectory: true)
    }

    /// Where a new Files column fetches to.
    public static func newFilesFolder(in temporary: URL = FileManager.default.temporaryDirectory) -> URL {
        root(in: temporary).appendingPathComponent("files-\(UUID().uuidString.prefix(8))", isDirectory: true)
    }

    /// Where a room's file is fetched to be shown.
    public static func roomFolder(_ room: String, in temporary: URL = FileManager.default.temporaryDirectory) -> URL {
        root(in: temporary).appendingPathComponent("room-files", isDirectory: true).appendingPathComponent(room, isDirectory: true)
    }

    /// A folder itself, not a link nor anything else (lstat).
    static func isFolder(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    /// What an earlier version named a Files column's folder: `agentswitch-files-` and eight of UUID's hex digits.
    static func isOldFilesFolder(_ name: String) -> Bool {
        let prefix = "agentswitch-files-"
        guard name.hasPrefix(prefix) else { return false }
        let rest = name.dropFirst(prefix.count)
        return rest.count == 8 && rest.allSatisfy { "0123456789ABCDEF".contains($0) }
    }

    /// The folders to count and clear; a path in `keeping` (or under one) is left out, as is anything above one.
    public static func folders(in temporary: URL = FileManager.default.temporaryDirectory, keeping: Set<String> = []) -> [URL] {
        let fm = FileManager.default
        let kept = keeping.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        func free(_ url: URL) -> Bool {
            let p = url.standardizedFileURL.path
            return !kept.contains { $0 == p || $0.hasPrefix(p + "/") || p.hasPrefix($0 + "/") }
        }
        var found: [URL] = []
        // The app's own folder: each column's folder, each room's.
        let root = root(in: temporary)
        if isFolder(root) {
            for name in ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted() {
                let url = root.appendingPathComponent(name, isDirectory: true)
                guard isFolder(url) else { continue }
                if name == "room-files" {
                    for room in ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted() {
                        let r = url.appendingPathComponent(room, isDirectory: true)
                        if isFolder(r), free(r) { found.append(r) }
                    }
                } else if name.hasPrefix("files-") || name.hasPrefix(clearingPrefix), free(url) {
                    found.append(url)
                }
            }
        }
        // An earlier version's.
        for name in ((try? fm.contentsOfDirectory(atPath: temporary.path)) ?? []).sorted() where name == "agentswitch-room-files" || isOldFilesFolder(name) {
            let url = temporary.appendingPathComponent(name, isDirectory: true)
            if isFolder(url), free(url) { found.append(url) }
        }
        return found
    }

    /// Bytes and files under one folder, nothing followed through a link.
    static func measure(_ folder: URL) -> (bytes: Int64, files: Int) {
        var bytes: Int64 = 0, files = 0
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey], options: []) else { return (0, 0) }
        for case let url as URL in walk {
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if v?.isSymbolicLink == true { files += 1; continue }
            if v?.isRegularFile == true { files += 1; bytes += Int64(v?.fileSize ?? 0) }
        }
        return (bytes, files)
    }

    /// Bytes and files under the folders, none claimed. Off the main thread: it walks the disk.
    public static func measure(in temporary: URL = FileManager.default.temporaryDirectory, keeping: Set<String> = [],
                               claims: MacCopyClaims = .shared) -> (bytes: Int64, files: Int) {
        folders(in: temporary, keeping: keeping.union(claims.held())).map(measure).reduce((0, 0)) { ($0.0 + $1.bytes, $0.1 + $1.files) }
    }

    /// A folder taken away by a clearing, emptied outside the lock (one an interrupted clearing left is taken next time).
    static let clearingPrefix = ".clearing-"

    /// Removes the folders (a link in them goes as a link): what it freed. A folder is taken away (renamed into the
    /// app's folder) only while `claims` is locked and nothing claims it, so a preview or download that claims its
    /// folder before making it never loses it (review #1140); then it is emptied with the lock let go. Off the main thread.
    @discardableResult
    public static func clear(in temporary: URL = FileManager.default.temporaryDirectory, keeping: Set<String> = [],
                             claims: MacCopyClaims = .shared) -> (bytes: Int64, files: Int) {
        let fm = FileManager.default
        let root = root(in: temporary)
        var st = stat()
        if lstat(root.path, &st) != 0 { try? fm.createDirectory(at: root, withIntermediateDirectories: false) }
        guard isFolder(root) else { return (0, 0) }
        var bytes: Int64 = 0, files = 0
        for folder in folders(in: temporary, keeping: keeping) {
            let away = root.appendingPathComponent("\(clearingPrefix)\(UUID().uuidString)", isDirectory: true)
            let taken: Bool = folder.lastPathComponent.hasPrefix(clearingPrefix) && folder.deletingLastPathComponent().path == root.path
                ? true
                : claims.unlessClaimed(folder) { isFolder(folder) && rename(folder.path, away.path) == 0 }
            guard taken else { continue }
            let gone = folder.lastPathComponent.hasPrefix(clearingPrefix) ? folder : away
            let had = measure(gone)
            try? fm.removeItem(at: gone)
            let left = isFolder(gone) ? measure(gone) : (0, 0)
            bytes += had.bytes - left.0
            files += had.files - left.1
        }
        return (bytes, files)
    }
}

/// Which copies' folders are in use now — an open Files column's, a room's file being fetched or shown — shared by the
/// fetching and the clearing (review #1140). Claim a folder before making it; the claim lasts as long as the object.
public final class MacCopyClaims: @unchecked Sendable {
    public static let shared = MacCopyClaims()
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    public init() {}

    /// Holds `folder` until the claim goes; waits while a clearing is taking a folder away.
    public func claim(_ folder: URL) -> MacCopyClaim {
        let path = folder.standardizedFileURL.path
        lock.lock(); counts[path, default: 0] += 1; lock.unlock()
        return MacCopyClaim { [self] in
            lock.lock()
            if let n = counts[path], n > 1 { counts[path] = n - 1 } else { counts[path] = nil }
            lock.unlock()
        }
    }

    public func held() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        return Set(counts.keys)
    }

    /// `take` with the lock held, if nothing claims `folder`, anything in it or anything it is in.
    func unlessClaimed(_ folder: URL, _ take: () -> Bool) -> Bool {
        let p = folder.standardizedFileURL.path
        lock.lock(); defer { lock.unlock() }
        guard !counts.keys.contains(where: { $0 == p || $0.hasPrefix(p + "/") || p.hasPrefix($0 + "/") }) else { return false }
        return take()
    }
}

/// A held claim: let go when it goes.
public final class MacCopyClaim: @unchecked Sendable {
    private let release: () -> Void
    init(_ release: @escaping () -> Void) { self.release = release }
    deinit { release() }
}
