import Foundation
import Security

/// The phone's end-to-end key for what its Macs push (push-v2-plan.md §2.1): 32 random bytes made once, given to each
/// paired Mac over the pinned connection, never to the relay. Kept in the keychain group the app, the widget and the
/// notification extension share (`AgentSwitchKeychainGroup`), this device only, readable after the first unlock — the
/// card is drawn on a locked phone — and not synced or backed up. A key put aside (a Mac unpaired) still opens what is
/// on its way for `keptFor`.
public struct PushKeys: Codable, Equatable, Sendable {
    public struct Old: Codable, Equatable, Sendable {
        public let key: Data
        public let retired: Date
    }

    public private(set) var current: Data
    public private(set) var old: [Old]

    public static let keptFor: TimeInterval = 7 * 24 * 3600

    public init(current: Data, old: [Old] = []) {
        self.current = current
        self.old = old
    }

    /// A new key of 32 random bytes.
    public static func fresh() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        }
        return Data(bytes)
    }

    public var kid: String { PushSeal.kid(current) }

    /// Every key that may still open something: the current one first.
    public func all(now: Date = Date()) -> [Data] {
        [current] + old.filter { now.timeIntervalSince($0.retired) < Self.keptFor }.map(\.key)
    }

    /// A new current key; the one before kept for `keptFor`, those older than that gone.
    public mutating func rotate(now: Date = Date(), to key: Data = PushKeys.fresh()) {
        old = [Old(key: current, retired: now)] + old.filter { now.timeIntervalSince($0.retired) < Self.keptFor }
        current = key
    }
}

/// The keys' keychain item.
public enum PushKeyStore {
    static let service = "com.agentswitch.push-key"
    static let account = "e2e"

    private static func query(_ group: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecAttrAccessGroup as String: group]
    }

    /// The group named in the bundle's Info.plist (the app's, the widget's, the extension's); nil where it has none.
    public static var group: String? {
        guard let g = Bundle.main.object(forInfoDictionaryKey: "AgentSwitchKeychainGroup") as? String, !g.isEmpty, !g.hasPrefix("$(") else { return nil }
        return g
    }

    /// What reading the keys came to: for the log (`LiveLog`), why there are none.
    public enum Lookup: Sendable {
        /// The bundle names no keychain group.
        case noGroup
        /// The keychain's answer where it gave nothing (-25300 none kept, -25308 the phone not unlocked since it
        /// started, -34018 the group not in the entitlements).
        case missing(OSStatus)
        /// Kept but not readable as keys.
        case unreadable
        case found(PushKeys)

        public var keys: PushKeys? {
            if case .found(let keys) = self { return keys }
            return nil
        }

        /// For the log: never the keys, only how many.
        public var summary: String {
            switch self {
            case .noGroup: "no keychain group"
            case .missing(let status): "keychain status \(status)"
            case .unreadable: "keychain item unreadable"
            case .found(let keys): "\(keys.all().count) key(s) in the keychain"
            }
        }
    }

    public static func lookup(group: String? = group) -> Lookup {
        guard let group else { return .noGroup }
        var q = query(group)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return .missing(status) }
        guard let keys = try? JSONDecoder().decode(PushKeys.self, from: data) else { return .unreadable }
        return .found(keys)
    }

    public static func load(group: String? = group) -> PushKeys? { lookup(group: group).keys }

    @discardableResult
    /// Kept in the keychain, and its copy in the app group's folder written to match (`PushKeyCopy`).
    public static func save(_ keys: PushKeys, group: String? = group, copyIn folder: URL? = ChannelsShelf.folder) -> Bool {
        guard let group, let data = try? JSONEncoder().encode(keys) else { return false }
        let q = query(group)
        let update: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add.merge(update) { _, new in new }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { return false }
        PushKeyCopy.write(keys, in: folder)
        return true
    }

    /// The keys, made and kept the first time (the app's side); nil where the keychain cannot keep them. Kept keys
    /// have their copy written where it is missing or not the same (review #2408: a phone that had its keys before the
    /// copy was made). The app's alone: the widget only reads.
    public static func ensure(group: String? = group, copyIn folder: URL? = ChannelsShelf.folder) -> PushKeys? {
        if let keys = load(group: group) {
            PushKeyCopy.write(keys, in: folder)
            return keys
        }
        let keys = PushKeys(current: PushKeys.fresh())
        return save(keys, group: group, copyIn: folder) ? keys : nil
    }
}

/// The keys' copy in the app group's folder (lead #2407): on a real phone the Live Activity is drawn by a process the
/// system keeps from the keychain, so a pushed state it could not open was thrown away and the card never changed on a
/// push. Written by the app whenever the keys are kept, readable after the first unlock as the keychain item is, never
/// in a backup; the old keys with when they were put aside, `all()` leaving out those past `keptFor` as it does.
public enum PushKeyCopy {
    public static let file = "push-keys.json"

    public static func url(in folder: URL? = ChannelsShelf.folder) -> URL? { folder?.appendingPathComponent(file) }

    public static func read(in folder: URL? = ChannelsShelf.folder) -> PushKeys? {
        guard let url = url(in: folder), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PushKeys.self, from: data)
    }

    /// Written where it is not already the same; false where there is no group or it could not be.
    @discardableResult
    public static func write(_ keys: PushKeys, in folder: URL? = ChannelsShelf.folder) -> Bool {
        guard var url = url(in: folder) else { return false }
        if read(in: folder) == keys { return true }
        guard let data = try? JSONEncoder().encode(keys) else { return false }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            // Set again after each write: an atomic write is a new file.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            return true
        } catch {
            // None rather than one that could be backed up or read by others: the keychain still has them.
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }
}
