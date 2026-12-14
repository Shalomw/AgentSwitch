import Foundation

/// How this Mac's service gets the iPhones' lock-screen cards and alerts to them (push v2, user #1455 #1460;
/// room-files push-v2-plan.md §0): `phone` — nothing leaves the Mac, the phone updates them itself while it runs;
/// `relay` — the service sends them, sealed end to end, through a relay the user names. `GET|PUT /push/settings`,
/// this Mac's own service only.
public struct PushSettings: Decodable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable { case phone, relay }

    /// One paired phone as the service sees it.
    public struct Phone: Decodable, Equatable, Sendable, Identifiable {
        public var device: String
        public var name: String
        /// It has registered what a push needs here (its key and a handle for the relay in use).
        public var pushing: Bool
        public var lastPushAt: Date?
        public var lastError: String?
        public var id: String { device }

        public init(device: String, name: String, pushing: Bool, lastPushAt: Date? = nil, lastError: String? = nil) {
            self.device = device
            self.name = name
            self.pushing = pushing
            self.lastPushAt = lastPushAt
            self.lastError = lastError
        }

        enum CodingKeys: String, CodingKey { case device, name, pushing, lastPushAt, lastError }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            device = try c.decode(String.self, forKey: .device)
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            pushing = (try? c.decodeIfPresent(Bool.self, forKey: .pushing)) ?? false
            // Milliseconds, as the other routes give times.
            lastPushAt = (try? c.decodeIfPresent(Double.self, forKey: .lastPushAt)).flatMap { $0 }.map { Date(timeIntervalSince1970: $0 / 1000) }
            let error = (try? c.decodeIfPresent(String.self, forKey: .lastError)) ?? nil
            lastError = error?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? error : nil
        }
    }

    /// A mode this app does not know (a newer service's) reads as nil: the page then changes nothing by itself.
    public var mode: Mode?
    public var relay: String?
    /// The saved relay's own certificate, as taken when it was saved (SHA-256 of its DER, lowercase hex; lead #1808):
    /// shown to be checked against the server's. Nil: one the system trusts, or none yet.
    public var pin: String?
    public var phones: [Phone]

    public init(mode: Mode?, relay: String? = nil, pin: String? = nil, phones: [Phone] = []) {
        self.mode = mode
        self.relay = relay
        self.pin = pin
        self.phones = phones
    }

    enum CodingKeys: String, CodingKey { case mode, relay, pin, phones }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try c.decodeIfPresent(String.self, forKey: .mode)).flatMap(Mode.init(rawValue:))
        relay = (try? c.decodeIfPresent(String.self, forKey: .relay)) ?? nil
        pin = ((try? c.decodeIfPresent(String.self, forKey: .pin)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
        phones = (try? c.decodeIfPresent([Phone].self, forKey: .phones)) ?? []
    }
}

/// What `PUT /push/settings` takes. `relay` left out when only the mode changes: the service keeps the address it has.
public struct PushSettingsUpdate: Encodable, Equatable, Sendable {
    public var mode: PushSettings.Mode
    public var relay: String?

    public init(mode: PushSettings.Mode, relay: String? = nil) {
        self.mode = mode
        self.relay = relay
    }
}

/// The page's checks and sentences, before anything is sent (the service checks again and says why not).
public enum PushWords {
    /// A fingerprint as shown: in groups of eight, to be read against the server's.
    public static func fingerprint(_ pin: String) -> String {
        stride(from: 0, to: pin.count, by: 8).map { i in
            let start = pin.index(pin.startIndex, offsetBy: i)
            return String(pin[start..<pin.index(start, offsetBy: min(8, pin.count - i))])
        }.joined(separator: " ")
    }

    /// The address as it will be sent: trimmed, without a trailing `/`.
    public static func normalized(_ relay: String) -> String {
        var s = relay.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Why the address can not be saved; nil when it can (in the service's words, packages/daemon/src/push/settings.ts). `https://` only, but for this Mac itself
    /// (127.0.0.1, localhost, ::1), where `http://` is let through for trying a relay out.
    public static func relayProblem(_ relay: String) -> String? {
        let s = normalized(relay)
        if s.isEmpty { return "请填写中转服务器地址" }
        guard let url = URLComponents(string: s), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else {
            return "中转服务器地址不是一个网址"
        }
        if url.user != nil || url.password != nil { return "中转服务器地址里不能带用户名或密码" }
        if url.query != nil || url.fragment != nil { return "中转服务器地址里不能带 ? 或 #" }
        switch scheme {
        case "https": return nil
        case "http": return isLocal(host) ? nil : "中转服务器地址必须以 https:// 开头（只有本机调试可以用 http://）"
        default: return "中转服务器地址必须以 https:// 开头（只有本机调试可以用 http://）"
        }
    }

    static func isLocal(_ host: String) -> Bool {
        ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host.lowercased())
    }

    /// A phone's state on its row: `Pushing` once it has registered here, `Waiting` until then (it registers when its
    /// app next opens).
    public static func status(_ phone: PushSettings.Phone, mode: PushSettings.Mode?) -> (word: String, on: Bool) {
        guard mode == .relay else { return ("Phone Only", false) }
        return phone.pushing ? ("Pushing", true) : ("Waiting", false)
    }
}

public extension DaemonClient {
    /// `GET /push/settings`.
    func pushSettings() async throws -> PushSettings {
        try decode(PushSettings.self, try await call("GET", "/push/settings"))
    }

    /// `PUT /push/settings`: 204; an address the service will not take is a 400 saying why.
    func savePushSettings(_ update: PushSettingsUpdate) async throws {
        _ = try await call("PUT", "/push/settings", body: try JSONEncoder().encode(update))
    }
}
