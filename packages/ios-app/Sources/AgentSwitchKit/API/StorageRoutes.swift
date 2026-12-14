import Foundation

// Settings › Storage (docs/files-v0.md §17, user #1031, #1034; as the Mac's AgentSwitchMacCore/Storage — the packages
// share no code): what the Mac's service measures and clears — each room's shared folder, its caches and what nobody
// owns any more. Said in the app's own words, by each place's `key` and each outcome's `code` (user #1752, lead #1758):
// the service's Chinese `label`, `busy`, `error` and `left` only for a key or a code the app does not know.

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

        /// Its name as the app says it (user #1752): by its key; the service's label for one the app does not know.
        public var name: String { StorageWords.name(key) ?? label }
        /// Why it cannot be cleared now, as the app says it: by its key; the service's words for another.
        public var busyWords: String? { busy.map { key == "release-update" ? "Updating" : $0 } }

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
        /// Why it was not cleared, by code (lead #1758): `absent`, `starting`, `updating`, `failed`; nil from a Mac before.
        public let code: String?
        /// Why some of it stayed (attachments whose pictures could not be kept, folders the Trash would not take).
        public let left: String?
        /// The same by code and count (`pictures`, `no-copies`, `unsure`, `trash`); nil from a Mac before.
        public let held: [Held]?

        public struct Held: Decodable, Equatable, Sendable {
            public let code: String
            public let count: Int
        }
    }

    public let results: [Result]
    public let report: StorageReport

    public var freed: Int64 { results.reduce(0) { $0 + $1.bytes } }

    /// What to say of each place that did not all go: `Name: why` — by code, the service's words where there is none
    /// the app knows.
    public func problems(names: [String: String]) -> [String] {
        results.flatMap { r -> [String] in
            let name = names[r.key] ?? StorageWords.name(r.key) ?? r.key
            let error = r.error.map { said in r.code.flatMap(StorageWords.refused) ?? said }
            let known = r.held?.compactMap { StorageWords.held($0.code, $0.count) } ?? []
            let left = r.held != nil && known.count == r.held?.count && !known.isEmpty ? known.joined(separator: " ") : r.left
            return [error, left].compactMap { $0 }.map { "\(name): \($0)" }
        }
    }
}

/// `POST /rooms/:id/files/remove`: each path's outcome, and what it freed.
public struct RoomFilesRemoved: Decodable, Equatable, Sendable {
    public struct Result: Decodable, Equatable, Sendable, Identifiable {
        public let path: String
        public let size: Int64?
        public let error: String?
        /// Why it was not deleted, by code (lead #1808): `no-folder`, `bad-path`, `record`, `gone`, `not-file`,
        /// `failed`; nil from a Mac before.
        public let code: String?
        public var id: String { path }

        /// Why it was not deleted, in the app's words; the service's for a code the app does not know.
        public var errorWords: String? { error.map { said in code.flatMap(StorageWords.notRemoved) ?? said } }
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

/// The page's sentences, in the app's words (user #1752), and the quick picks of a room's files.
public enum StorageWords {
    /// `1.2 GB · 34 files`.
    public static func room(_ room: StorageReport.Room) -> String { "\(FileSize.short(room.bytes)) · \(count(room.files, "file"))" }

    public static func freed(_ bytes: Int64) -> String { "Freed \(FileSize.short(bytes))." }

    /// A Mac whose service has no `/storage`.
    public static let older = "Update the Mac to see and clear its storage here."

    /// A place's name by its key (user #1752); nil for one the app does not know.
    public static func name(_ key: String) -> String? {
        switch key {
        case "release-update": "Downloaded Updates"
        case "kept-pictures": "Session Image Copies"
        case "attachments": "Closed Terminal Attachments"
        case "uploads": "Unsent Uploads"
        case "terminal-files": "Closed Terminal Config Files"
        case "room-folders": "Deleted Channel Folders"
        default: nil
        }
    }

    /// Why a place was not cleared, by its code (lead #1758); nil for one the app does not know.
    public static func refused(_ code: String) -> String? {
        switch code {
        case "clearing": "Already clearing. Try again in a moment."
        case "absent": "Not on this Mac."
        case "starting": "The Mac is still reconnecting its terminals. Try again in a moment."
        case "updating": "An update is downloading or waiting to install. Try again once it is installed."
        case "failed": "Could not be cleared."
        default: nil
        }
    }

    /// Why some of a place stayed, by its code and how many (lead #1758); nil for a code the app does not know.
    public static func held(_ code: String, _ n: Int) -> String? {
        switch code {
        case "pictures": "Kept attachments from \(count(n, "terminal")): they hold pictures no copy could be made of."
        case "no-copies": "Kept attachments from \(count(n, "terminal")): they hold pictures this Mac keeps no copies of, and old sessions would lose them."
        case "unsure": "Kept the files of \(count(n, "terminal")) that may still be in use."
        case "trash": "\(count(n, "folder")) could not be moved to the Trash and stayed."
        default: nil
        }
    }

    /// Why a file of a room's shared folder was not deleted, by its code (lead #1808); nil for one the app does not know.
    public static func notRemoved(_ code: String) -> String? {
        switch code {
        case "no-folder": "The channel has no shared folder yet."
        case "bad-path": "Not a path in the shared folder."
        case "record": "The channel's own record; not deleted."
        case "gone": "Already gone."
        case "not-file": "Not a file."
        case "failed": "Could not be deleted."
        default: nil
        }
    }

    /// `1 file`, `3 files`.
    static func count(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }

    /// The question before a place is cleared: the shared folders of deleted rooms go to the Trash, the rest is gone.
    public static func clearQuestion(_ places: [StorageReport.Place]) -> (title: String, message: String) {
        let bytes = places.reduce(0) { $0 + $1.bytes }
        let title = places.count == 1 ? "Clear \(places[0].name)?" : "Clear These \(places.count) Items?"
        let trash = places.contains { $0.key == "room-folders" }
        let gone = places.contains { $0.key != "room-folders" }
        var message = "About \(FileSize.short(bytes)) will be freed. "
        if trash { message += gone ? "Deleted channel folders go to the Trash; the rest cannot be recovered." : "The folders go to the Trash, where they can be restored." }
        else { message += "This cannot be undone." }
        return (title, message)
    }

    /// `Move to Trash` when all that goes is the shared folders of deleted rooms.
    public static func clearWord(_ places: [StorageReport.Place]) -> String {
        !places.isEmpty && places.allSatisfy { $0.key == "room-folders" } ? "Move to Trash" : "Clear"
    }

    public static func removeQuestion(count: Int, bytes: Int64) -> (title: String, message: String) {
        ("Delete \(Self.count(count, "file")) (\(FileSize.short(bytes)))?", "This cannot be undone.")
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
