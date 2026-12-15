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
        settle(lookup(group: group), copy: { _ = PushKeyCopy.write($0, in: folder) }) {
            let keys = PushKeys(current: PushKeys.fresh())
            return save(keys, group: group, copyIn: folder) ? keys : nil
        }
    }

    /// What `ensure` does with what reading the keys came to (review #2413): kept keys are taken, their copy written;
    /// new ones are made only where the keychain says none are kept. A read refused for now (the phone not unlocked
    /// since it started, say) or an item that does not read gives none this time — never new keys over the ones the
    /// Macs seal with, nor over a copy that opens what they push.
    static func settle(_ found: Lookup, copy: (PushKeys) -> Void, make: () -> PushKeys?) -> PushKeys? {
        switch found {
        case .found(let keys):
            copy(keys)
            return keys
        case .missing(errSecItemNotFound):
            return make()
        case .noGroup, .missing, .unreadable:
            return nil
        }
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

    /// Written where it is not already the same and settled (`settled`); false where there is no group or it could
    /// not be. Made whole aside — mode 600, protected until the first unlock, kept from backups before a byte of it is
    /// written — and only then put in the copy's place (review #2412): a write cut short leaves no copy that others
    /// could read or a backup take, and one already there with the same keys is settled before it is taken as written.
    @discardableResult
    public static func write(_ keys: PushKeys, in folder: URL? = ChannelsShelf.folder) -> Bool {
        guard let folder, let url = url(in: folder) else { return false }
        if read(in: folder) == keys, settled(url) { return true }
        guard let data = try? JSONEncoder().encode(keys) else { return false }
        let fm = FileManager.default
        // What a write cut short left aside.
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(asidePrefix) {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
        var aside = folder.appendingPathComponent(asidePrefix + UUID().uuidString)
        do {
            guard fm.createFile(atPath: aside.path, contents: nil, attributes: attributes) else { throw CocoaError(.fileWriteUnknown) }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try aside.setResourceValues(values)
            let handle = try FileHandle(forWritingTo: aside)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            try handle.synchronize()
            guard rename(aside.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            return true
        } catch {
            try? fm.removeItem(at: aside)
            // None rather than one that is not settled: the keychain still has them.
            if !settled(url) { try? fm.removeItem(at: url) }
            return false
        }
    }

    static let asidePrefix = ".push-keys.aside."

    private static var attributes: [FileAttributeKey: Any] {
        var a: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        a[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        return a
    }

    /// Mode 600, kept from backups, protected until the first unlock (where files are protected).
    static func settled(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attrs[.posixPermissions] as? Int).map({ $0 & 0o777 }) == 0o600,
              (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true else { return false }
        #if os(iOS)
        // None said where files are not protected (the simulator).
        let protection = attrs[.protectionKey] as? FileProtectionType
        return protection == nil || protection == .completeUntilFirstUserAuthentication
        #else
        return true
        #endif
    }
}
