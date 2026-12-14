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
            func named(_ folder: URL, _ ours: (String) -> Bool) -> [URL] {
                ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { ours($0.lastPathComponent) }
            }
            // And what a clearing moved aside and did not get to delete (the app stopped meanwhile): only by the name
            // it gives, `.cleared-<UUID>` (review #1329).
            return [temp.appendingPathComponent("record-pictures", isDirectory: true)] + named(temp) { $0.hasPrefix("room-export-") }
                + named(temp, isAside) + named(caches, isAside)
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
    /// file downloading or shown in the system's viewer, a room's export on its way to the share sheet. What is in use
    /// is asked again for each thing as it is taken, not once at the start (review #1311): a picture opened while the
    /// clearing is under way stays too.
    public static func clear(_ folders: [URL]) { clear(folders, before: nil) }

    /// `before`: called as each thing is come to (tests: to open something mid-way).
    static func clear(_ folders: [URL], before: ((URL) -> Void)?) {
        for folder in folders { take(folder, before: before) }
    }

    private enum Step: Sendable {
        /// Moved out of the way, to be deleted.
        case away(URL)
        /// Something under it is in use: each thing in it on its own.
        case into
        case left
    }

    private static func take(_ url: URL, before: ((URL) -> Void)?) {
        before?(url)
        let path = key(url)
        // Asked and moved aside under the lock a hold takes: a hold either came first, and it stays, or comes after,
        // and finds the place empty to make again. The deleting, which may be long, is outside.
        let step: Step = held.withLock { held in
            let inside = held.keys.filter { $0 == path || $0.hasPrefix(path + "/") }
            if inside.contains(path) { return .left }
            if !inside.isEmpty { return .into }
            return aside(url).map(Step.away) ?? .left
        }
        switch step {
        case .away(let gone): try? FileManager.default.removeItem(at: gone)
        case .into:
            for child in (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] {
                take(child, before: before)
            }
        case .left: break
        }
    }

    private static let asidePrefix = ".cleared-"

    /// A name `aside` gives.
    static func isAside(_ name: String) -> Bool {
        name.hasPrefix(asidePrefix) && UUID(uuidString: String(name.dropFirst(asidePrefix.count))) != nil
    }

    /// `url` renamed beside itself, out of every path a hold may name; nil when it is not there.
    private static func aside(_ url: URL) -> URL? {
        let gone = url.deletingLastPathComponent().appendingPathComponent(asidePrefix + UUID().uuidString)
        do { try FileManager.default.moveItem(at: url, to: gone); return gone } catch { return nil }
    }

    // MARK: - in use

    private static let held = LockedBox<[String: Int]>([:])

    /// `url` — a file or a folder, there yet or not — is in use until `release`: a clearing leaves it.
    public static func hold(_ url: URL) { held.withLock { $0[key(url), default: 0] += 1 } }

    public static func release(_ url: URL) { release(url, removing: false) }

    /// Let go, and — `removing` — gone once nothing else holds it: decided and moved aside under the one lock, so a
    /// hold taken meanwhile is not lost; deleted outside it.
    public static func release(_ url: URL, removing: Bool) {
        let k = key(url)
        let gone: URL? = held.withLock { held in
            let n = held[k] ?? 0
            held[k] = n > 1 ? n - 1 : nil
            guard removing, held[k] == nil else { return nil }
            return aside(URL(fileURLWithPath: k))
        }
        if let gone { try? FileManager.default.removeItem(at: gone) }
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
