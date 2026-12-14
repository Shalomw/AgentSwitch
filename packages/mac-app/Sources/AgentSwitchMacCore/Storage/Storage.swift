import Foundation

// Settings › Storage (docs/files-v0.md §17, user #1031, #1034): what a node's service measures and clears — each
// room's shared folder, its caches and what nobody owns any more — and what this Mac keeps of its own. Said in the
// app's language (user #1752, lead #1759): each place by its `key`, each outcome by its `code` and `held`; the
// service's Chinese `label`, `busy`, `error` and `left` only for a key or a code the app does not know. No note.

/// The language the app speaks where it says more than short words (user #1752): Chinese when the Mac's first
/// language is, else English.
public enum AppLanguage {
    public static var chinese: Bool { Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true }
}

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

        /// Its name as the app says it: by its key; the service's label for one the app does not know.
        public func name(zh: Bool = AppLanguage.chinese) -> String { StorageWords.name(key, zh: zh) ?? label }
        /// Why it cannot be cleared now: by its key (an update on its way); the service's words for another.
        public func busyWords(zh: Bool = AppLanguage.chinese) -> String? { busy.map { key == "release-update" ? (zh ? "正在更新" : "Updating") : $0 } }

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
        /// Why it was not cleared, by code (`absent`, `starting`, `updating`, `failed`); nil from a node before.
        public let code: String?
        /// Why some of it stayed, by code and count (`pictures`, `no-copies`, `unsure`, `trash`); nil from a node before.
        public let held: [Held]?

        public struct Held: Decodable, Equatable, Sendable {
            public let code: String
            public let count: Int
        }
    }

    public let results: [Result]
    public let report: StorageReport

    public var freed: Int64 { results.reduce(0) { $0 + $1.bytes } }
    public var errors: [String] { results.flatMap { [$0.error, $0.left].compactMap { $0 } } }

    /// What to say of each place that did not all go: `Name: why` — by code, the service's words where the app knows
    /// none (all of `held`, or its `left`).
    public func problems(names: [String: String], zh: Bool = AppLanguage.chinese) -> [String] {
        results.flatMap { r -> [String] in
            let name = names[r.key] ?? StorageWords.name(r.key, zh: zh) ?? r.key
            let error = r.error.map { said in r.code.flatMap { StorageWords.refused($0, zh: zh) } ?? said }
            let known = r.held?.compactMap { StorageWords.held($0.code, $0.count, zh: zh) } ?? []
            let left = r.held != nil && known.count == r.held?.count && !known.isEmpty ? known.joined(separator: zh ? "；" : " ") : r.left
            return [error, left].compactMap { $0 }.map { zh ? "“\(name)”：\($0)" : "\(name): \($0)" }
        }
    }
}

/// `POST /rooms/:id/files/remove`: each path's outcome, and what it freed.
public struct RoomFilesRemoved: Decodable, Equatable, Sendable {
    public struct Result: Decodable, Equatable, Sendable, Identifiable {
        public let path: String
        public let size: Int64?
        public let error: String?
        /// Why not, as a code (lead #1808): `no-folder`, `bad-path`, `record`, `gone`, `not-file`, `failed`.
        public let code: String?
        public var id: String { path }
        public init(path: String, size: Int64? = nil, error: String? = nil, code: String? = nil) {
            self.path = path; self.size = size; self.error = error; self.code = code
        }

        /// Why it was not deleted, in the app's language (review #1788); a code it does not know: the service's words.
        public func problem(zh: Bool = AppLanguage.chinese) -> String? {
            guard let error else { return nil }
            let why: String? = switch code {
            case "no-folder": zh ? "这个群还没有共享文件夹" : "This channel has no shared folder yet."
            case "bad-path": zh ? "路径不对" : "Not a path in the shared folder."
            case "record": zh ? "群自己的记录不能在这里删" : "The channel's own record cannot be deleted here."
            case "gone": zh ? "这个文件已经不在共享文件夹里了" : "No longer in the shared folder."
            case "not-file": zh ? "不是文件" : "Not a file."
            case "failed": zh ? "删不掉：\(error)" : "Could not be deleted: \(error)"
            default: nil
            }
            let said = why ?? error
            return zh ? "“\(path)”：\(said)" : "\(path): \(said)"
        }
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

/// The page's sentences, in the app's language (user #1752), and the quick picks of a room's files. English as the
/// iPhone says it.
public enum StorageWords {
    /// A place's name by its key (lead #1759); nil for one the app does not know.
    public static func name(_ key: String, zh: Bool = AppLanguage.chinese) -> String? {
        switch key {
        case "release-update": zh ? "已下载的更新" : "Downloaded Updates"
        case "kept-pictures": zh ? "会话图片副本" : "Session Image Copies"
        case "attachments": zh ? "已关闭终端的附件" : "Closed Terminal Attachments"
        case "uploads": zh ? "未发送的上传" : "Unsent Uploads"
        case "terminal-files": zh ? "已关闭终端的配置文件" : "Closed Terminal Config Files"
        case "room-folders": zh ? "已删除群的共享文件夹" : "Deleted Channel Folders"
        default: nil
        }
    }

    /// Why a place was not cleared, by its code (409's `clearing` too); nil for one the app does not know.
    public static func refused(_ code: String, zh: Bool = AppLanguage.chinese) -> String? {
        switch code {
        case "clearing": zh ? "已经在清理，请稍后再试" : "Already clearing. Try again in a moment."
        case "absent": zh ? "这台节点没有这一项" : "Not on this node."
        case "starting": zh ? "服务刚启动，终端还在接回，请稍后再试" : "The service is still reconnecting its terminals. Try again in a moment."
        case "updating": zh ? "更新正在下载或等待安装，装好后再试" : "An update is downloading or waiting to install. Try again once it is installed."
        case "failed": zh ? "没能清理" : "Could not be cleared."
        default: nil
        }
    }

    /// Why some of a place stayed, by its code and how many; nil for a code the app does not know.
    public static func held(_ code: String, _ n: Int, zh: Bool = AppLanguage.chinese) -> String? {
        switch code {
        case "pictures": zh ? "保留了 \(n) 个终端的附件：里面有图片没能留副本" : "Kept attachments from \(count(n, "terminal")): they hold pictures no copy could be made of."
        case "no-copies": zh ? "保留了 \(n) 个终端的附件：这台节点不保存图片副本，旧会话会丢失这些图片" : "Kept attachments from \(count(n, "terminal")): they hold pictures this node keeps no copies of, and old sessions would lose them."
        case "unsure": zh ? "保留了 \(n) 个可能还在使用的终端的文件" : "Kept the files of \(count(n, "terminal")) that may still be in use."
        case "trash": zh ? "\(n) 个文件夹没能移到废纸篓，留在原处" : "\(count(n, "folder")) could not be moved to the Trash and stayed."
        default: nil
        }
    }

    /// `1.2 GB · 34 files`.
    public static func room(_ room: StorageReport.Room, zh: Bool = AppLanguage.chinese) -> String {
        "\(FilesText.size(room.bytes, short: false)) · " + (zh ? "\(room.files) 个文件" : count(room.files, "file"))
    }

    public static func freed(_ bytes: Int64, zh: Bool = AppLanguage.chinese) -> String {
        zh ? "已释放 \(FilesText.size(bytes, short: false))" : "Freed \(FilesText.size(bytes, short: false))."
    }

    /// The question before a place is cleared: the shared folders of deleted rooms go to the Trash, the rest is gone.
    public static func clearQuestion(_ places: [StorageReport.Place], zh: Bool = AppLanguage.chinese) -> (title: String, message: String) {
        let bytes = FilesText.size(places.reduce(0) { $0 + $1.bytes }, short: false)
        let trash = places.contains { $0.key == "room-folders" }
        let gone = places.contains { $0.key != "room-folders" }
        if zh {
            let title = places.count == 1 ? "清理“\(places[0].name(zh: true))”？" : "清理这 \(places.count) 项？"
            var message = "将释放约 \(bytes)，"
            if trash { message += gone ? "已删除群的共享文件夹会移到废纸篓，其余删除后无法恢复" : "这些文件夹会移到废纸篓，需要时还能从那里找回" }
            else { message += "删除后无法恢复" }
            return (title, message)
        }
        let title = places.count == 1 ? "Clear \(places[0].name(zh: false))?" : "Clear These \(places.count) Items?"
        var message = "About \(bytes) will be freed. "
        if trash { message += gone ? "Deleted channel folders go to the Trash; the rest cannot be recovered." : "The folders go to the Trash, where they can be restored." }
        else { message += "This cannot be undone." }
        return (title, message)
    }

    public static func removeQuestion(count n: Int, bytes: Int64, zh: Bool = AppLanguage.chinese) -> (title: String, message: String) {
        let size = FilesText.size(bytes, short: false)
        return zh ? ("删除 \(n) 个文件（\(size)）？", "删除后无法恢复") : ("Delete \(count(n, "file")) (\(size))?", "This cannot be undone.")
    }

    /// `1 file`, `3 files`.
    static func count(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }

    /// The dissolve question's extra sentence when the shared folder holds something (brief §4).
    public static func dissolveFolder(bytes: Int64, files: Int) -> String? {
        guard files > 0 || bytes > 0 else { return nil }
        return "共享文件夹（\(FilesText.size(bytes, short: false))）会移到废纸篓"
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
