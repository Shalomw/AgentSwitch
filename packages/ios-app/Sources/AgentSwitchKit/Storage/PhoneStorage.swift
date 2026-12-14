import AgentSwitchLive
import Foundation

/// What the app keeps on this phone that can go (user #1032: 手机 设置 里也加「存储」：已缓存的图片和文件大小 + 清除): copies
/// of what the Mac has, read again when needed. Not the pairing, the settings, the passwords' lock, nor a file on its way
/// to the Mac (`uploads`).
public enum PhoneStorage {
    public enum Part: String, CaseIterable, Sendable {
        /// Files opened from the Mac for the system's viewer (Caches/agentswitch-files; emptied at each start too).
        case files
        /// The pages' last answers, shown at once and with no network (`ResponseCache`, Caches/responses).
        case pages
        /// Pictures of a session's record opened whole, a room's export (tmp).
        case temporary
        /// The members' pictures the island draws from (the app group's `live-avatars`): drawn again at its next update.
        case island
    }

    /// The folders of `part`, under the app's `caches` and `temp`.
    public static func folders(_ part: Part, caches: URL, temp: URL, island: URL? = LivePictures.folder) -> [URL] {
        switch part {
        case .island: return island.map { [$0] } ?? []
        case .files: return [caches.appendingPathComponent("agentswitch-files", isDirectory: true)]
        case .pages: return [caches.appendingPathComponent("responses", isDirectory: true)]
        case .temporary:
            let exports = ((try? FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("room-export-") }
            return [temp.appendingPathComponent("record-pictures", isDirectory: true)] + exports
        }
    }

    /// This app's.
    public static func folders(_ part: Part) -> [URL] {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return [] }
        return folders(part, caches: caches, temp: fm.temporaryDirectory)
    }

    /// What the files under `folders` take on the disk.
    public static func bytes(_ folders: [URL]) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        var total: Int64 = 0
        for folder in folders {
            guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { continue }
            for case let url as URL in walk {
                guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
                total += Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
            }
        }
        return total
    }

    /// Gone, each folder whole — but what is in use (`hold`) and the folders it is in stay (review #1116, #1299): a
    /// file downloading or shown in the system's viewer, a room's export on its way to the share sheet.
    public static func clear(_ folders: [URL]) { clear(folders, keeping: Array(held.value.keys)) }

    static func clear(_ folders: [URL], keeping: [String]) {
        for folder in folders { remove(folder, keeping: keeping) }
    }

    private static func remove(_ url: URL, keeping: [String]) {
        let path = key(url)
        let inside = keeping.filter { $0 == path || $0.hasPrefix(path + "/") }
        if inside.isEmpty { try? FileManager.default.removeItem(at: url); return }
        // Itself in use: left whole.
        if inside.contains(path) { return }
        for child in (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] {
            remove(child, keeping: inside)
        }
    }

    // MARK: - in use

    private static let held = LockedBox<[String: Int]>([:])

    /// `url` — a file or a folder, there yet or not — is in use until `release`: a clearing leaves it.
    public static func hold(_ url: URL) { held.withLock { $0[key(url), default: 0] += 1 } }

    public static func release(_ url: URL) { release(url, removing: false) }

    /// Let go, and gone once nothing else holds it — the same file opened twice (the Files page and a room) keeps its
    /// folder until both are done; decided and removed under the one lock, so a hold taken meanwhile is not lost.
    public static func release(_ url: URL, removing: Bool) {
        let k = key(url)
        held.withLock { held in
            let n = held[k] ?? 0
            held[k] = n > 1 ? n - 1 : nil
            if removing, held[k] == nil { try? FileManager.default.removeItem(atPath: k) }
        }
    }

    /// One path for one place: its folder's links followed (`/var` is `/private/var`), whether it is there yet or not.
    static func key(_ url: URL) -> String {
        // The nearest folder that is there, with its links followed; the rest of the path as it is.
        var base = url.standardizedFileURL
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: base.path), base.path != "/" {
            rest.insert(base.lastPathComponent, at: 0)
            base = base.deletingLastPathComponent()
        }
        return rest.reduce(base.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.path
    }
}
