import Foundation

/// `_agentswitch._tcp` on the remote port, TXT `v=1` and `fp=<first 16 hex of the certificate fingerprint>`
/// (app-v0 §4 Bonjour). The phone prefers a discovered address whose `fp` matches the one it pinned.
public enum BonjourRecord {
    public static let serviceType = "_agentswitch._tcp."
    public static let domain = "local."
    public static let prefixLength = 16

    /// Lowercase hex without separators, first 16 characters; nil when it is not a SHA-256 hex string.
    public static func fingerprintPrefix(_ fingerprint: String) -> String? {
        let hex = fingerprint.lowercased().filter { $0 != ":" && !$0.isWhitespace }
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        return String(hex.prefix(prefixLength))
    }

    public static func txt(fingerprint: String) -> [String: Data]? {
        guard let fp = fingerprintPrefix(fingerprint) else { return nil }
        return ["v": Data("1".utf8), "fp": Data(fp.utf8)]
    }

    /// `AgentSwitch on <Mac 名称>`, the name the pairing payload's `bonjour` field carries.
    public static func serviceName(computerName: String) -> String {
        "AgentSwitch on \(computerName)"
    }

    /// What to advertise, or nil while the remote listener is not known.
    public struct Advertisement: Equatable, Sendable {
        public let name: String
        public let port: Int
        public let txt: [String: Data]
    }

    public static func advertisement(info: RemoteInfo?, fallbackPort: Int, computerName: String) -> Advertisement? {
        guard let info, info.enabled, let fp = info.fingerprint, let txt = txt(fingerprint: fp) else { return nil }
        return Advertisement(name: info.bonjour ?? serviceName(computerName: computerName),
                             port: info.port ?? fallbackPort, txt: txt)
    }
}

/// After `Blocked` (a registration that neither succeeded nor failed in `BonjourFollowUp.publishTimeout`): macOS may
/// let it through later (the user allowed Local Network) without telling the registration, so the app looks for its
/// own service instead, sooner first and then once a minute; only when it is still not there by then is it registered
/// anew, which the phones would see go and come back (lead #3600, #3602, #3603).
public struct BonjourFollowUp: Equatable, Sendable {
    public static let publishTimeout: Double = 10
    public static let firstLook: Double = 5
    public static let longestWait: Double = 60
    public static let blocked = StatusLine("Blocked：请在“系统设置 › 隐私与安全性 › 本地网络”中允许 AgentSwitch。", .warning)

    /// Looks that found nothing.
    public private(set) var misses = 0

    public init() {}

    /// Seconds between the first look (as soon as it says `Blocked`) and the second.
    public var firstWait: Double { Self.firstLook }

    /// A look found nothing: the seconds to the next one, doubling to a minute, and whether to register anew now
    /// (only once a whole minute went by without it).
    public mutating func missed() -> (wait: Double, registerAnew: Bool) {
        let waited = wait(after: misses)
        misses += 1
        return (wait(after: misses), waited >= Self.longestWait)
    }

    private func wait(after misses: Int) -> Double {
        min(Self.firstLook * pow(2, Double(misses)), Self.longestWait)
    }

    /// A service found on the network is this Mac's own: the same name, port and certificate (`fp` in its TXT) as
    /// what it advertises; another Mac of the same name on the same port has another certificate (review #3609).
    public static func isOurs(name: String, port: Int, txtRecord: Data?, of advertisement: BonjourRecord.Advertisement) -> Bool {
        guard let mine = advertisement.txt["fp"], let theirs = fingerprint(txtRecord: txtRecord) else { return false }
        return name == advertisement.name && port == advertisement.port && theirs == mine
    }

    /// `fp` of a TXT record as it came off the network: nil when there is none, it has no value (Foundation gives
    /// `NSNull`, which a cast to `[String: Data]` crashes on; review #3613), or the record does not parse.
    static func fingerprint(txtRecord: Data?) -> Data? {
        guard let txtRecord else { return nil }
        let fields = NetService.dictionary(fromTXTRecord: txtRecord) as NSDictionary?
        return fields?.object(forKey: "fp") as? Data
    }

    public static func published(port: Int) -> StatusLine {
        StatusLine("Published · Port \(port)", .ok)
    }
}
